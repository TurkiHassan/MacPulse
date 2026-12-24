import Foundation

let args = CommandLine.arguments

if args.contains("--auto-clean") {
    exit(CleanerCLI.runAutoClean(dryRun: args.contains("--dry-run")))
} else if args.contains("--dry-run") {
    exit(CleanerCLI.runAutoClean(dryRun: true))
} else if args.contains("--status") {
    exit(CleanerCLI.printStatus())
} else {
    MacPulseApp.main()
}
