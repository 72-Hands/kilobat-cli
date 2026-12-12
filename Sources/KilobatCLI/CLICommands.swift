import Foundation

struct CLIRoute {
    let name: String
    let handler: [String]
    let flags: Set<Character>
    let parameters: String
    let summary: String
    let group: String

    var words: [String] { name.split(separator: " ").map(String.init) }
    var acceptsJSON: Bool { flags.contains("j") }
    var writes: Bool { flags.contains("w") }
    var needsYes: Bool { flags.contains("!") }
    var streams: Bool { flags.contains("s") }
    var listKey: String? {
        switch name {
        case "usage list": return "daily"
        case "devices list": return "devices"
        case "networks list", "dns list": return "networks"
        case "games list": return "games"
        case "credit list": return "providers"
        case "service-speed list": return "targets"
        case "packs list": return "packs"
        case "household list": return "peers"
        case "connections list": return "connections"
        case "agents list": return "sessions"
        case "quotas list": return "quotas"
        case "rules list": return "rules"
        default: return flags.contains("a") ? "" : nil
        }
    }
    var usage: String { parameters.isEmpty ? name : name + " " + parameters }
}

enum CLICommands {
    // The command paths below are the common source for routing, help, completion and schema.
    // j: existing structured result, a: array, u: handler already emits JSON, w: write,
    // !: requires --yes without a terminal, s: streams.
    static let routes: [CLIRoute] = {
        var group = ""
        return definitions.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\t")
            if fields.count == 1 { group = fields[0]; return nil }
            precondition(fields.count == 5, "Invalid route: \(line)")
            return CLIRoute(name: fields[0], handler: fields[1].split(separator: " ").map(String.init),
                            flags: Set(fields[2]), parameters: fields[3], summary: fields[4], group: group)
        }
    }()

    static let definitions = """
    Monitor
    traffic show	status	j		Show live per-app traffic and the session budget
    traffic watch	status --watch	js		Stream live per-app traffic and the session budget
    usage list	report	ja	[--days 1…365] [--summary] [--csv]	Export recorded usage or daily totals and top apps
    usage compare	report compare	j	--total <amount> [--period <period>] [--from <date>] [--to <date>] [--network <name>] [--unit <unit>] [--direction both|download|upload] [--csv]	Compare recorded usage with a router or provider
    bandwidth show	bandwidth	j	[app] [hour|day|week|month] [--back N]	Show bandwidth by app and time period
    app-policy show	access-policy	j	<bundle-id>	Show the connections an app declares
    health list	health-history	ja	[--hours 1…720]	List past router, internet and DNS checks
    overlay run	overlay	s	[--port 7171] [--target internet|router|match|<game>:<region>]	Run a local ping overlay for OBS
    proxy show	proxy	j	[--controller <host:port>] [--secret-stdin]	Show proxy apps and the system proxy
    proxy list	proxy routes	ja	[--app <name>]	List proxy routes and nodes
    proxy run	proxy test	ja		Test the current proxy nodes
    vpn show	vpn	j		Show the VPN and possible DNS or IPv6 leaks
    vpn run	vpn leaks	j		Test whether DNS, IPv6 or UDP bypasses the VPN
    calls list	calls	ja	[--limit 1…200]	List call reports
    remote list	remote	ja	[--limit 1…200] [--kind ssh|mosh|desktop]	List remote session reports
    stream show	stream status	j	[--port N] [--password-stdin]	Show OBS connection and stream status
    stream run	stream check	j!	[--bitrate <kbps>] [--measure|--no-measure]	Check OBS upload headroom, using up to 16 MB if measured
    stream list	stream reports	ja	[--limit 1…200]	List OBS stream reports
    cloud-gaming show	cloud-gaming status	j		Show the current cloud gaming session
    cloud-gaming list	cloud-gaming reports	ja	[--limit 1…200]	List cloud gaming session reports
    household list	household	j		List paired Macs and their activity
    smarthome show	smarthome	j		Show Matter, Thread and HomeKit devices
    support-report create	support-report	jw	[--hours 1…168] [--host <host>] [--route <watch-id>] [--include-sites] [--markdown|--html] [--file <path>]	Prepare an ISP or IT report
    plan show	plan	j	[--days 7…90]	Compare recorded speeds with your plan
    router show	router	j	[--all]	Check the router against its usual readings
    router setup	router connect	j	[fritzbox|unifi|mikrotik|openwrt]	Show how to connect your router
    router list	router devices	j		List traffic by device on the connected router
    router delete	router disconnect	jw!		Forget the connected router and delete its Keychain entry
    service-speed show	service-speed	j	[--all]	Show recorded speeds to online services
    service-speed list	service-speed --list	j		List services available for testing
    service-speed run	service-speed --test	j!	<service> [--budget-mb 5…25]	Measure a download using up to 25 MB
    hotspot show	hotspot	j	[--all] [--carrier <id>] [--detect]	Show hotspot speed and carrier limits
    hotspot list	hotspot carriers	ja		List supported hotspot carriers
    week show	week	j	[--weeks-ago 0…12]	Show the weekly connection digest
    credit show	credit	j	[--provider <id>] [--country <code>] [--price <monthly>] [--month <month>] [--draft]	Estimate outage credit and optionally draft a claim
    credit list	credit providers	j	[--country <code>]	List known outage credit policies
    networks list	networks	j		List remembered networks, profiles and budgets
    networks update	networks cost	jw	<metered|unmetered|automatic> [name]	Set the cost of a network
    networks delete	networks forget	jw!	<name>	Delete a network's remembered settings
    Diagnose
    connection diagnose	diagnose	j		Check Wi-Fi, router, internet, DNS and sign-in
    portal show	portal	j		Show the current Wi-Fi sign-in page
    portal run	portal open			Open the Wi-Fi sign-in page in your browser
    radar show	radar	j		Show Wi-Fi signal strength and score
    radar watch	radar --watch	js		Stream Wi-Fi signal scores while you move
    speed run	speedtest	j!	[--budget-mb 1…80] [--single|--parallel] [--progress]	Measure speed and loaded latency, using up to 80 MB
    speed compare	speed-compare	j	[<test> <test>]	Compare two saved speed tests
    ip show	ip	j	[--public]	Show the default interface, VPN and optionally public IP
    ethernet list	wired	j		List Ethernet ports, adapters and negotiated speeds
    shares list	shares	ja		List mounted network shares and host reachability
    macos show	macos	j		Compare networking before and after the last macOS upgrade
    latency run	stutter	j	[--seconds 10…60] [--target <host>]	Look for periodic latency spikes
    starlink show	starlink	j	[--hours 1…720]	Show Starlink dish status and outages
    games list	games	j		List supported games and data centres
    games run	games --game	j	<game>	Ping a game's data centres
    games benchmark	games --all	j		Ping the data centres of every supported game
    games match	games --match	j		Find and ping the server of the current match
    dns show	dns			Show system DNS
    dns update	dns	w	<provider|IP|automatic|flush>	Change or flush system DNS
    dns list	dns fastest	j	[--all]	Show measured DNS timings for saved networks
    dns automate	dns auto	jw	<on|off> [--network <name>]	Set automatic fastest-DNS selection
    dns exclude	dns exclude	w	<resolver>	Exclude a resolver from fastest-DNS checks
    dns include	dns include	w	<resolver>	Include a resolver in fastest-DNS checks
    dns fallback	dns fallback	jw	<resolver|off>	Set the fallback DNS resolver
    Wi-Fi
    wifi show	wifi status	j		Show current Wi-Fi signal, channel and link rate
    wifi update	wifi	w	<on|off|restart|disconnect>	Change the Wi-Fi interface state
    wifi join	wifi join	w	<name> [--password-stdin]	Join a network using a saved password or stdin
    wifi list	wifi known	ja		List saved networks
    wifi password	wifi password	j	<name>	Show a saved password after macOS confirms access
    wifi share	wifi share	j!	<name>	Show a saved password and shareable QR code
    nodes list	wifi nodes	j		List access points on the current mesh network
    nodes update	wifi nodes name	w	<node> <name>	Set or clear a mesh node's name
    nodes run	wifi reconnect	jw		Reconnect to the closer access point
    roams list	wifi roams	j	[--hours N] [--csv|--text]	List recent Wi-Fi roams
    access-points list	wifi scan	ja	[--details] [--csv]	List nearby access points
    access-points watch	wifi watch	js	[--for 2m] [--every 15s] [--csv]	Watch the signal of nearby access points
    steering show	wifi steering	j		Show Wi-Fi steering and band recommendations
    wakes list	wakes	ja	[--days N]	List reconnection times after waking
    low-latency run	low-latency on	ws	[--for <duration>] [--until-quit <app>]	Temporarily pause AWDL for calls and games
    low-latency stop	low-latency off	w		Restore AWDL
    airdrop show	airdrop status	j		Show AirDrop visibility and link
    airdrop update	airdrop	w	<everyone|contacts|off>	Open AirDrop visibility settings
    bluetooth list	bluetooth	j		List Bluetooth devices and Wi-Fi coexistence
    bluetooth diagnose	bluetooth audio	j		Diagnose Bluetooth sound dropouts
    local run	local check	j	[--quick]	Check for local printers, displays and speakers
    Awake & agents
    awake run	awake	jw	[--for <duration>] [--until-quiet] [--quiet 1…60] [--app <id>] [--display] [--lid-closed] [--while-frontmost <app>] [-- <command> [args]]	Keep the Mac awake or wrap a command
    sessions list	sessions	ja	[--days 1…365]	List awake sessions and agent runs
    agents list	agent-log	j	[--all] [--since <time>] [--agent <name>] [--flagged]	List an agent's recorded network activity
    agents watch	agent-log --watch	js	[--agent <name>] [--flagged]	Stream the network activity of running agents
    history delete	history clear	jw!	--hour|--today|--all	Delete host histories for the selected period
    history forget	history forget	jw!	<host> [--subdomains]	Delete a host from recorded histories
    agents record	agent-event	w	<kind> [--agent <name>] [--session <id>] [--cwd <path>] [--message <text>] [--stdin-json|--json-arg]	Record an agent event from a hook
    connection check	why	j	<url|host> [--app <id>] [--proxy <url>] [--context <context>] [--failed-at <time>] [--error <text>]	Find which layer stops a connection
    services show	down	j	[service|host…] [--all]	Check service status and reachability
    services list	down --list	j		List supported public status pages
    restrictions show	restrictions	j	--country <code>	Show published network restrictions by country
    connection explain	explain	ja	<process|host…> [--process <name>] [--host <host>]	Explain a process or destination
    path show	path	j		Show filters, VPNs and DNS along the network path
    conditions show	conditions	j		Check network, power and thermal conditions
    Control
    profiles list	profile	ua		List profiles and show the active one
    profiles update	profile	w	<name>	Select a network profile
    rules list	rules	j	[--profile <name>]	List saved rules for a profile
    rules allow	allow	w	<app> [--developer] [--profile <name>] [--minutes 1…1440]	Save an allow rule
    rules block	block	w	<app> [--developer] [--profile <name>] [--minutes 1…1440]	Save a block rule
    rules delete	reset	w!	<app> [--developer] [--profile <name>]	Delete an app rule
    rules create	rules add	jw	<allow|block> <app> <domain|IP|CIDR> [--port N] [--protocol any|tcp|udp] [--direction <direction>] [--exact] [--profile <name>] [--minutes N]	Create an app destination rule
    rules remove	rules remove	jw!	<rule-id>	Delete a destination rule
    blocklists list	blocklists	j		List subscribed blocklists
    blocklists create	blocklists add	jw	<https-url> [--name <name>]	Subscribe to a blocklist
    blocklists delete	blocklists remove	jw!	<id>	Delete a blocklist subscription
    blocklists enable	blocklists on	jw	<id>	Enable a blocklist subscription
    blocklists disable	blocklists off	jw	<id>	Disable a blocklist subscription
    blocklists update	blocklists update	jw		Refresh subscribed blocklists
    connections list	connections	j		List current connection log entries
    connections show	connections --hits	j		Show rule hit counts
    destination-prompts list	ask-destinations	j		List apps that ask before reaching a new site
    destination-prompts enable	ask-destinations on	jw	<app>	Ask before an app reaches a new site
    destination-prompts disable	ask-destinations off	jw	<app>	Stop asking before an app reaches a new site
    new-apps list	new-apps	j		List apps awaiting review
    new-apps update	new-apps reviewed	jw	<app-id>	Mark an app as reviewed
    new-apps delete	new-apps clear	jw!		Delete the list of apps awaiting review
    budget show	limit			Show the current network's budget
    budget update	limit	w	[GB] [--mode off|alert|block] [--cycle <cycle>] [--reset-day N] [--alert <percentages>]	Change the current network's budget
    quotas list	quota --list	j		List per-app quotas and usage
    quotas update	quota	w	<app> <GB> [--upload] [--all-networks]	Save a per-app quota
    quotas delete	quota	w!	<app>	Delete a per-app quota
    packs list	pack status	j		List data packs and projected usage
    packs create	pack add	jw	<GB> <days|YYYY-MM-DD> [--network <name>] [--name <label>] [--start <date>]	Add a data pack
    packs update	pack correct	jw	<GB-left> [--pack <name>]	Set a data pack's remaining data
    packs end	pack end	jw	[--pack <name>]	End a pack and keep it in history
    updaters show	updaters	j		Show updaters paused on metered networks
    updaters update	updaters	jw	<on|off>	Set whether to pause updaters
    uploads list	uploads	j		List live uploads and held apps
    uploads hold	uploads hold	jw	<app> [--until <condition>]	Hold an upload until a better connection
    uploads resume	uploads resume	jw	<app>	Resume a held upload
    settings list	settings	j		List available settings and their values
    settings show	settings	j	<name>	Show one setting
    settings update	settings	jw	<name> <value>	Change one setting
    approvals list	approvals	ja		List apps waiting for approval
    approvals allow	approve	jw	<app-id> [--minutes N] [--duration <duration>] [--scope host|domain|anywhere]	Request approval for a waiting app
    approvals deny	deny	jw	<app-id> [--minutes N] [--duration <duration>] [--scope host|domain|anywhere]	Deny a waiting app
    hosts block	block-host	jw	<domain|IP|CIDR> [--app <id>]	Block connections to a host
    hosts unblock	unblock-host	jw!	<domain|IP|CIDR> [--app <id>]	Delete a host block
    verdict show	verdict	j	[<host>] [--app <id>] [--port N] [--incoming]	Show the rule that decides a connection
    verdict list	verdict --blocked	ja	[1…50]	List verdicts from the latest blocked attempts
    protection show	protect status	j		Show threat, tracker and agent protection
    protection enable	protect on	w	[--threats] [--trackers] [--agents] [--list <id>]	Enable protection
    protection disable	protect off	w	[--threats] [--trackers] [--agents] [--list <id>]	Disable protection
    protection update	protect update	jw		Download the current protection lists
    protection check	protect check	j	<host>	Check whether Protection blocks a host
    protection allow	protect allow	w	<host>	Allow a host past the protection lists
    protection delete	protect unallow	w!	<host>	Delete a protection exception
    process stop	quit	w!	<PID> [--force]	Ask a process to quit or force it to stop
    Setup
    open	open			Open the Mac app
    doctor	doctor	j		Check macOS, the app, filter and traffic monitoring
    login	login			Show how to use Kilobat on this Mac
    logout	logout			Show the local sign-in state
    auth status	auth status	j		Show whether this installation needs an account
    completion	completion		<zsh|bash|fish|--man>	Print a shell completion script
    schema	schema	j	[command…]	Describe commands, arguments and machine output
    update	update			Show how to update this installation
    version	version	j		Show the version and build revision
    mcp	mcp			Run the MCP server over stdio
    help	help		[command…]	Show usage for Kilobat or a command
    Expert tools
    blocked list	blocked-history	ua		List archived blocked-flow metadata
    destination-rules list	connection-rules	ua		List destination rules
    destination-rules create	connection-rule	w	<allow|block> <app> <host> [port] [direction]	Save a destination rule
    destination-rules delete	remove-connection-rule	w!	<UUID>	Delete a destination rule
    destinations list	destinations	ja	[--pid PID]	List observed process sockets
    devices list	devices	ja	[--all] [--bonjour]	List devices on the network
    devices name	devices name	w	<MAC> <name>	Set or clear a device name
    devices mark	devices mark	w	<MAC> <mine|unknown|ignored>	Classify a device
    devices type	devices type	w	<MAC> <type|auto>	Set a device type
    interfaces list	interfaces	ja		List physical and VPN interface counters
    route run	trace	jw	<host> [--rounds 2…10] [--protocol udp|icmp] [--max-hops N] [--size N]	Trace a route and save the probes locally
    route watch	trace --watch	js	<host> [--interval 5s] [--for 15m] [--protocol udp|icmp] [--max-hops N] [--size N] [--alert] [--csv]	Watch a route and save the rounds locally
    dns run	dns-benchmark	u		Measure resolver timings
    dns export	dns-profile		<https-endpoint>	Export an encrypted DNS profile as XML
    lan run	lan-test	j	<server> [--reverse]	Run a five-second iperf3 LAN test
    blocklist show	blocklist status			Show the imported domain list
    blocklist update	blocklist import	w	<path>	Import domains from a file
    blocklist delete	blocklist clear	w!		Delete the imported domain list
    domain-exceptions create	domain-exception	w	<app> <domain>	Save a domain exception
    networks remember	remember-network	w		Remember the current profile and budget
    scope update	scope	w	<external|wifi|wired>	Set the traffic monitoring scope
    http run	http-check	j	<url>	Measure DNS, TCP, TLS and first-byte timings
    router-counters show	router-counters	u	<control-url>	Read whole-router UPnP counters
    signature show	signature		<PID>	Show process signing details
    bonjour list	bonjour		<_service._tcp>	List Bonjour service instances
    hosts list	discover		<private-IP-or-subnet>	Discover local hosts using nmap
    packets record	capture	w	<interface> <file.pcap>	Capture packets to a file after administrator confirmation
    device wake	wake	!	<MAC-address>	Send a local Wake-on-LAN packet
    spots list	spots	ua		List saved Wi-Fi spots
    spots create	spots save	w	<name>	Save a Wi-Fi spot
    spots delete	spots remove	w!	<id>	Delete a saved Wi-Fi spot
    scans list	scan-history	ua	[--csv]	List saved Wi-Fi scans
    routes list	route-history	ua		List saved route probes
    routes show	route-history --host	j	<host>	Show a host's route probes
    route-watches list	route-history --watches	ja		List saved route watches
    route-watches show	route-history --watch	j	<id> [--csv]	Show a saved route watch
    outages list	outages	ua	[--days N]	List saved outages
    speed list	speed-history	ua	[--days N]	List saved speed tests
    """
}
