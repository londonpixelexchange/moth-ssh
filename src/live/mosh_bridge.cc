// Moth SSH adapter for the upstream Mosh client. One instance per session worker.
#include <poll.h>
#include <xlocale.h>
#include "completeterminal.h"
#include "networktransport.h"
#include "user.h"
#include "fatal_assert.h"
#include "networktransport-impl.h"
#include "terminaldisplay.h"
#include "terminaloverlay.h"
#include "timestamp.h"

namespace Terminal {
#include "display.inc"
}

namespace {
using Transport = Network::Transport<Network::UserStream, Terminal::Complete>;
struct Locale {
    // Physical iPhones can provide UTF-8 without regional locale data.
    locale_t utf8 = newlocale(LC_CTYPE_MASK, "UTF-8", nullptr);
    locale_t previous = utf8 ? uselocale(utf8) : nullptr;
    ~Locale() {
        if (previous) uselocale(previous);
        if (utf8) freelocale(utf8);
    }
};

struct Client {
    Locale locale;
    Transport net;
    Terminal::Display display{false};
    Terminal::Framebuffer last;
    Overlay::PredictionEngine predictions;
    uint64_t next_prediction = UINT64_MAX;
    uint64_t rendered = 0;
    uint64_t last_resume = 0;
    std::string frame;

    Client(Network::UserStream &blank, Terminal::Complete &initial,
           const char *host, const char *port, const char *key, int w, int h)
        : net(blank, initial, key, host, port),
          last(w,h) {
        if (!locale.previous) throw std::runtime_error("UTF-8 unavailable");
        net.set_send_delay(1);
        net.get_current_state().push_back(Parser::Resize(w,h));
    }

    void render(const unsigned char *data, size_t count, bool reset, bool repaint) {
        frame.clear();
        const auto number = net.get_remote_state_num();
        const auto now = frozen_timestamp();
        if (!number || (number == rendered && !count && !reset && now < next_prediction))
            return;

        const auto &remote = net.get_latest_remote_state().state;
        const auto &fb = remote.get_fb();
        predictions.set_local_frame_acked(net.get_sent_state_acked());
        predictions.set_local_frame_late_acked(remote.get_echo_ack());
        predictions.set_send_interval(net.send_interval());
        predictions.set_local_frame_sent(net.get_sent_state_last());

        // Never carry confidence across a submitted command or speculate on a
        // paste, an escape sequence or a partial UTF-8 character.
        if (reset || (count && (count != 1 || data[0] < 0x20 || data[0] > 0x7f))) {
            predictions.reset();
        } else if (count && !fb.ds.origin_mode) {
            predictions.new_user_byte(static_cast<char>(data[0]), fb);
        }
        if (fb.ds.origin_mode) predictions.reset();
        predictions.cull(fb);
        // Overlay only a copy. The transport needs its original server snapshot.
        auto visible = fb;
        predictions.apply(visible);
        frame = display.new_frame(rendered && !repaint, last, visible);
        last = std::move(visible);
        rendered = number;
        const int wait = predictions.wait_time();
        next_prediction = wait == INT_MAX ? UINT64_MAX : now + wait;
    }

    void receive() {
        for (int i = 0; i < 32; ++i) {
            bool readable = false;
            for (int fd : net.fds()) {
                pollfd p{fd, POLLIN, 0};
                if (poll(&p, 1, 0) > 0 && (p.revents & POLLIN)) {
                    readable = true;
                    break;
                }
            }
            if (!readable) break;
            try { net.recv(); }
            catch (const Crypto::CryptoException &e) { if (e.fatal) throw; }
            catch (const Network::NetworkException &) { break; }
        }
    }
};
}

extern "C" Client *moth_mosh_new(const char *host, const char *port, const char *key,
                                  int w, int h) noexcept {
    try {
        freeze_timestamp();
        Network::UserStream blank;
        Terminal::Complete initial(w,h);
        return new Client(blank, initial, host, port, key, w, h);
    } catch (...) { return nullptr; }
}

extern "C" void moth_mosh_free(Client *c) noexcept { delete c; }

// The frame remains valid until the next pump. No callbacks cross the ABI.
extern "C" int moth_mosh_pump(Client *c, const unsigned char *data, size_t count,
                               int w, int h, bool repaint, bool close,
                               const char **bytes, size_t *length, int *delay) noexcept {
    try {
        freeze_timestamp();
        auto &net = c->net;
        c->receive();
        if (!net.shutdown_in_progress()) {
            if (close) net.start_shutdown();
            else {
                // The old socket may still be bound to a vanished interface.
                // Keep the authenticated session and its pending input intact.
                const auto now = frozen_timestamp();
                if (repaint && (!c->last_resume || now - c->last_resume >= 1000)) {
                    try {
                        net.resume_client();
                        c->last_resume = now;
                    } catch (const Network::NetworkException &) {
                        // Keep using the existing socket while the route comes back.
                    }
                }
                if (w && h) net.get_current_state().push_back(Parser::Resize(w,h));
                for (size_t i = 0; i < count; ++i)
                    net.get_current_state().push_back(Parser::UserByte(data[i]));
            }
        }
        // Predict against the last sent frame before tick assigns the next one.
        if (close) c->frame.clear();
        else c->render(data, count, repaint || (w && h) || net.shutdown_in_progress(), repaint);
        net.tick();
        *delay = net.wait_time();
        auto number = net.get_remote_state_num();
        const auto &latest = net.get_latest_remote_state();
        *bytes = c->frame.data();
        *length = c->frame.size();
        if (net.shutdown_acknowledged() || net.shutdown_ack_timed_out() ||
            net.counterparty_shutdown_ack_sent()) return 3;
        if (!number) return 0;
        return frozen_timestamp() - latest.timestamp > 8000 ? 2 : 1;
    } catch (...) { return -1; }
}
