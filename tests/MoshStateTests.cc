// Local checks for the embedded client's error boundaries.
#include <cassert>
#include <stdexcept>
#include "completeterminal.h"
#include "hostinput.pb.h"
#include "transportfragment.h"

template<class F> void expectSessionError(F operation) {
    try {
        operation();
    } catch (const std::runtime_error &) {
        return;
    }
    throw std::logic_error("Expected Mosh session error");
}

int main() {
    Terminal::Complete active(80, 24);
    expectSessionError([] { Terminal::Framebuffer invalid(80, 0); });
    auto resize = [](Terminal::Complete &term, int width, int height) {
        HostBuffers::HostMessage message;
        auto *grid = message.add_instruction()->MutableExtension(HostBuffers::resize);
        grid->set_width(width);
        grid->set_height(height);
        term.apply_string(message.SerializeAsString());
    };
    expectSessionError([] { Network::Fragment fragment(std::string("short")); });
    expectSessionError([] { Terminal::Complete(80, 24).apply_string(std::string(1, '\xff')); });
    for (auto size : {std::pair{0,24}, {-1,24}, {80,4097}, {4096,257}}) {
        expectSessionError([&] {
            Terminal::Complete other(80, 24);
            resize(other, size.first, size.second);
        });
    }
    resize(active, 92, 30);
    assert(active.get_fb().ds.get_width() == 92);
    assert(active.get_fb().ds.get_height() == 30);
}
