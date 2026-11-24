import FluoresceinKit

// The daemon launchd starts, as root, when the app or the tool asks for process counters.
// Everything it does is in `HelperService`.
HelperService.run()
