// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetlyWebRTCAEC",
    products: [.library(name: "MeetlyWebRTCAEC", targets: ["MeetlyWebRTCAEC"])],
    targets: [.binaryTarget(name: "MeetlyWebRTCAEC", path: "MeetlyWebRTCAEC.xcframework")]
)
