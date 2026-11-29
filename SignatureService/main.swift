import Foundation

// The signature service: an XPC service in the iMCP app bundle, outside App Sandbox,
// that checks MCP clients' running code for the app.
// See `SignatureService` in App/Controllers/SignatureService.swift.

// Only the app can look up a service in its bundle,
// and each connection must also come from code that satisfies the app's requirement.
let delegate = SignatureService.Listener(callerRequirement: CodeRequirement.server)
let listener = NSXPCListener.service()
listener.delegate = delegate
// For the service listener, `resume` doesn't return.
listener.resume()
