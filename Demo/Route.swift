import Foundation
import MothSSH

struct Login {
    let node: JumpHost
    var password = ""
    var key: Data?

    // Keep every borrowed string alive until the native client copies the route.
    static func open(_ route:[Login], destination:Destination = Destination(), session:String? = nil, attaching:Bool = false,
                     grid:(cols:Int,rows:Int)? = nil, pixels:(width:UInt32,height:UInt32) = (0,0)) -> OpaquePointer? {
        guard (1...5).contains(route.count) else { return nil }
        let size = grid.flatMap { grid -> (UInt32,UInt32)? in
            guard grid.cols > 0, grid.rows > 0,
                  let cols = UInt32(exactly:grid.cols), let rows = UInt32(exactly:grid.rows) else { return nil }
            return (cols,rows)
        } ?? (80,24)
        var entries = [MothEndpoint]()
        func append(_ index:Int) -> OpaquePointer? {
            if index == route.count {
                let options = MothOptions(keepalive:UInt32(clamping:destination.interval),
                    et_port:UInt16(destination.servicePort) ?? 0,transport:destination.mode.code,
                    tmux_mode:session == nil ? 0 : attaching ? 3 : destination.automaticTmux ? 1 : 2)
                return (session ?? "").withCString { name in
                    entries.withUnsafeBufferPointer { moth_open_route_pixels($0.baseAddress,$0.count,options,name,size.0,size.1,pixels.width,pixels.height) }
                }
            }
            let item = route[index], node = item.node
            guard node.valid, let port = UInt16(node.port), (0...2).contains(node.policy),
                  !node.pin.utf8.contains(0), !item.password.utf8.contains(0), item.key?.contains(0) != true else { return nil }
            var data = item.key ?? Data()
            data.append(0)
            defer { data.resetBytes(in:data.indices) }
            return node.connectionHost.withCString { host in
                node.user.withCString { user in
                    node.pin.withCString { pin in
                        item.password.withCString { password in
                            data.withUnsafeBytes { bytes in
                                entries.append(MothEndpoint(host:host,user:user,pin:pin,password:password,
                                    identity:bytes.bindMemory(to:CChar.self).baseAddress,port:port,policy:UInt8(node.policy)))
                                return append(index+1)
                            }
                        }
                    }
                }
            }
        }
        return append(0)
    }
}
