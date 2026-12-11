import Darwin
import Foundation
import HoloDiscCore

@main
struct HoloDiscMCPMain {
    static func main() async {
        setbuf(stdout, nil)
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--version") || args.contains("-v") {
            fputs("holodisc-mcp \(HoloDiscMCPServer.serverVersion)\n", stdout)
            return
        }
        if args.contains("--help") || args.contains("-h") {
            fputs("""
            holodisc-mcp \(HoloDiscMCPServer.serverVersion) — Headless HoloDisc MCP + MCP Apps server (stdio)

            Usage:
              holodisc-mcp [--read-only] [--allow-physical-burn] [--version] [--help]

            Options:
              --read-only            Expose only non-mutating inspection, preview, and drive-listing tools.
              --allow-physical-burn  Allow burn_disc(dry_run: false, confirm_physical_burn: true) to write physical BD-R media.
              --version              Print server version and exit.
              --help                 Show this help message.
            \n
            """, stderr)
            return
        }

        let readOnly = args.contains("--read-only")
        let allowPhysicalBurn = args.contains("--allow-physical-burn") && !readOnly
        let server = HoloDiscMCPServer(configuration: .init(
            readOnly: readOnly,
            allowPhysicalBurn: allowPhysicalBurn
        ))

        while let line = readLine(strippingNewline: true) {
            if let response = await server.handleLine(line) {
                var out = response + "\n"
                out.withUTF8 { buf in
                    guard let base = buf.baseAddress else { return }
                    var remaining = buf.count
                    var offset = 0
                    while remaining > 0 {
                        let written = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), remaining)
                        if written < 0 {
                            if errno == EINTR { continue }
                            break
                        }
                        if written == 0 { break }
                        offset += written
                        remaining -= written
                    }
                }
            }
        }
    }
}
