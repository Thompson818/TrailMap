var failures = 0
for path in CommandLine.arguments.dropFirst() {
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let package = try JSONDecoder().decode(TrailRoutePackage.self, from: data)
        try validate(package)
        print("\(URL(fileURLWithPath: path).lastPathComponent): decoded and validated; points=\(package.route.segments[0].points.count) geometry=\(package.route.segments[0].geometry?.count ?? 0)")
    } catch {
        failures += 1
        print("\(URL(fileURLWithPath: path).lastPathComponent): FAILED \(error)")
    }
}
if failures > 0 { exit(1) }
