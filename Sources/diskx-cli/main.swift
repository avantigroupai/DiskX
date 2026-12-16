import Foundation
import DiskXCore

let exitCode = DiskXCLIRunner.run(arguments: Array(CommandLine.arguments.dropFirst()))
exit(exitCode)
