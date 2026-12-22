import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--list") || arguments.contains("--route") || arguments.contains("--driver-state") {
    exit(CommandLineTool.run(arguments))
}
SimpleSoundSourceApp.main()
