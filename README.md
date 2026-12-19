# vpngw

**Turn a Raspberry Pi into an on-demand VPN gateway for your LAN.**

Point a device's gateway and DNS at the Pi and its traffic is NATed out your VPN tunnel — kill switch, DNS leak protection, and per-client rules included. Point it back at your router and that device is unaffected. Everything is toggled with one command and nothing touches the Pi's network config until you turn it on.

```
sudo vpngw on          → LAN clients you've pointed here now exit through the VPN
sudo vpngw status       → what's on, tunnel state, live packet counters
sudo vpngw off          → fully reversed, nothing left behind
```

## Why

Most VPN clients only protect the device they're installed on. This lets any device on your LAN — a smart TV, a game console, a guest's phone, anything that can't run a VPN client itself — route through the tunnel too, just by changing its gateway/DNS. And it's opt-in per device: nothing changes for devices you don't repoint.

## Features

- **On/off toggle** — `vpngw on` / `off` / `status`, nothing persists across reboots unless you ask it to
- **Kill switch** — if the tunnel drops, client traffic is dropped too, not silently sent out the plain uplink
- **DNS leak guard** — the Pi's own resolver traffic is also confined to the tunnel
- **Per-client rules, applied live** — `vpngw block <ip>` (no internet at all), `vpngw bypass <ip>` (skip the tunnel), `vpngw user-block <ssh-user>` (drop their outbound traffic, keep their SSH login working)
- **Ad blocking** — `vpngw ads on` answers known ad and tracker domains with `0.0.0.0` for every client, with built-in lists for Apple TV / smart-TV ad networks and for Iranian ad networks ([and one honest limit](#ad-blocking))
- **Web dashboard** — status, live per-client bandwidth, and one-click block/bypass from your phone
- **Auto-reconnect watchdog** — notices a dead tunnel and runs your VPN's reconnect command
- **`vpngw doctor`** — diagnoses the whole setup and tells you what's wrong before you hit it
- **`vpngw scan`** — lists every device on the LAN with its current routing state
- **IPv6 blocked by default** — no accidental bypass over v6
- **Self-contained** — dedicated iptables chains, `off` never touches rules it didn't create

## Requirements

- Raspberry Pi (or any Debian/Ubuntu box) with a single LAN-facing interface
- A VPN client already installed and able to bring up a tunnel interface (tested against xvpn's `xvpn-tun0`; any tunnel interface name works — set `VPN_IF`)
- Root access

## Install

```bash
git clone https://github.com/m-mahallati/vpngw.git
cd vpngw
sudo ./install.sh
```

The installer pulls in `dnsmasq`, `iptables`, `curl`, `dnsutils`, drops `vpngw` into `/usr/local/sbin`, installs the systemd unit, and auto-generates `/etc/vpngw.conf` from your current network. Check the detected values before first use:

```bash
sudo nano /etc/vpngw.conf
```

`VPN_IF` must match the tunnel your VPN client creates — confirm with `ip -br link` while the VPN is connected.

## Usage

```bash
sudo vpngw on        # enable — LAN clients now route through the tunnel
sudo vpngw off       # disable — all rules removed, dnsmasq stopped
sudo vpngw status    # what's on, tunnel state, packet counters
sudo vpngw doctor    # diagnose the whole setup
sudo vpngw scan      # every device on the LAN and how it's routed
sudo vpngw acct      # per-client bandwidth
sudo vpngw test      # confirm the exit IP and DNS really use the tunnel
sudo vpngw restart

sudo vpngw ads on    # block ad and tracker domains for every client
sudo vpngw ads status

sudo vpngw enable-boot    # come up automatically after a reboot
sudo vpngw disable-boot
```

You can also drive the systemd unit directly (`systemctl start|stop|status vpn-gateway`) — it just calls `vpngw on` / `vpngw off`.

### `vpngw doctor`

Run this first when something isn't working, or right after install. It checks dependencies, root/iptables access, config sanity (including whether the Pi's IP actually falls inside `LAN_CIDR`, and whether it's DHCP-assigned when it shouldn't be), whether the tunnel is up and carrying the default route, whether anything else is squatting on port 53, and whether `/etc/resolv.conf` conflicts with the DNS leak guard. Exits non-zero if it finds a real blocker, so it's usable in scripts.

### `vpngw scan`

```
IP               MAC                 HOSTNAME               STATE
────────────────────────────────────────────────────────────────
192.168.1.20     a4:83:e7:1c:44:90   living-room-tv         tunnel
192.168.1.42     3c:22:fb:0e:11:a2   kids-ipad              blocked
192.168.1.77     dc:a6:32:55:31:07   work-laptop            bypass
```

Pulls from the ARP table and dnsmasq's lease file, so you get hostnames without running a port scan. Uses `nmap -sn` to populate ARP if it happens to be installed, but doesn't require it.

## Client setup

On each device you want tunneled, set a static config:

| Field   | Value            |
|---------|------------------|
| IP      | any free LAN IP  |
| Netmask | your LAN netmask |
| Gateway | the Pi's IP      |
| DNS     | the Pi's IP      |

Devices you leave alone keep using the router and are unaffected. To confirm a client is tunneled, check its public IP at e.g. `ifconfig.me` before and after.

## Per-client rules

Two kinds of "blacklist", depending on what you mean:

```bash
sudo vpngw block 192.168.1.42      # no internet through the Pi at all
sudo vpngw unblock 192.168.1.42

sudo vpngw bypass 192.168.1.77     # skip the tunnel, use the normal uplink
sudo vpngw unbypass 192.168.1.77

sudo vpngw clients                 # show both lists
```

Both accept a single IP or a CIDR range (`192.168.1.32/27`). Changes are written to `/etc/vpngw.conf` and applied immediately if the gateway is running — no restart, no dropped sessions for anyone else.

**block** drops the client's forwarded traffic in both directions *before* the established-connections rule, so open sessions die the moment you block it, and also denies it the Pi's DNS. From that device's point of view the Pi is a black hole.

**bypass** sends the client out your normal uplink instead of the tunnel, un-NATed, so it looks to your router exactly as if the Pi weren't in the path.

This one needs policy routing, not just a firewall rule: the kernel picks a route *before* the FORWARD chain runs, so with the VPN up a packet is already bound for the tunnel by the time any iptables rule sees it. `vpngw` therefore adds a source-based `ip rule` per bypassed client, pointing at a small routing table (`BYPASS_TABLE`, default 51) whose default route is your router. The firewall rule alongside it only permits the result.

That means bypass needs to know your router's IP. It's auto-detected — from a LAN-pinned default route, then the full routing table, then the Pi's DHCP lease — but if your VPN client replaces the default route outright, detection can come up empty. Set it explicitly in that case:

```bash
LAN_GATEWAY="192.168.1.1"
```

`vpngw clients` shows `(routed via <router>)` for each bypassed client when the rules are actually live, and flags them in red if not. `vpngw doctor` checks the same thing.

A useful side effect: bypassed clients keep working when the tunnel is down, since their routing table has its own default and never depended on the VPN. By the same token the kill switch does not apply to them — a bypassed client is deliberately outside the tunnel, so `vpngw bypass` is a standing opt-out from VPN protection, not just a fallback for when the tunnel drops.

Switching a client between the two paths only affects *new* connections. Conntrack decides how a flow is NAT'd when it starts and replays that decision until the entry expires, so a connection opened while the client was bypassed carries no NAT binding; after `unbypass` it goes into the tunnel still sourced from the client's LAN address, and the VPN peer discards it. The reverse happens too — a tunnelled flow keeps its MASQUERADE binding to the tunnel address and is unroutable once it leaves via your router. Those connections are black holes until conntrack times them out, which for established TCP is five days, while brand-new connections work perfectly. The result looks exactly like "this one device lost the internet" even though the routing and firewall are correct.

`vpngw` therefore drops the conntrack entries for the client whenever `bypass` or `unbypass` changes its path. That does not rescue the old connection — its address on the far side has changed either way — but it turns a silent five-day hang into an immediate reset, which applications notice and recover from at once. That needs the `conntrack` tool (`apt install conntrack`); without it the command still works and warns you that open connections will hang until they expire.

Note the device is probably still using the Pi for DNS, and dnsmasq resolves over the tunnel — if you want it fully off the VPN, point its DNS at your router too.

Blocking wins if an address ends up in both lists.

### Blocking a local (SSH) user

Same idea, but for an account on the Pi rather than a device on the LAN. The user can still log in over SSH — everything they try to send out is dropped.

```bash
sudo vpngw user-block alice
sudo vpngw user-unblock alice
```

This adds an `-m owner --uid-owner alice -j DROP` rule to the OUTPUT chain, preceded by two exemptions that are always installed first:

```
-o lo                  -j RETURN     # loopback stays usable
-p tcp --sport 22      -j RETURN     # live SSH sessions survive
```

The `--sport 22` exemption is the important one. sshd's reply packets to a logged-in user are generated *as that user*, so without it a `--uid-owner` DROP would kill the very session you're blocking — including your own, if you ever block your own account. Change `SSH_PORT` in `/etc/vpngw.conf` if sshd isn't on 22.

Two caveats worth knowing:

- **It matches on uid, so `sudo` escapes it.** Anything the user runs as root comes from uid 0 and is not blocked. If that matters, take them out of the sudo group as well.
- **Existing connections drop instantly.** The owner match applies per-packet with no conntrack exemption, so downloads and sessions die the moment you run the command. `vpngw user-block` tells you how many processes that user currently has running.

## Ad blocking

```bash
sudo vpngw ads on              # download the lists, start blocking
sudo vpngw ads status          # state, domain counts, a live check
sudo vpngw ads test <domain>   # is this one blocked right now?
sudo vpngw ads off
```

dnsmasq is already answering DNS for every client, so blocking ads is a matter
of answering the ad domains with `0.0.0.0` instead of forwarding them. It
applies to **every device that uses the Pi for DNS** — there is no per-client
switch, because dnsmasq resolves the same way for everyone.

### Read this before you turn it on

**YouTube's in-video ads cannot be blocked by DNS.** Not by `vpngw`, not by
Pi-hole, not by anything that only sees domain names. YouTube serves the ad and
the video you asked for from the same `*.googlevideo.com` hosts, chosen
per-request; blocking that name blocks the video too. On an Apple TV, an Android
TV or a games console the app also pins its own connections, so there is nothing
to intercept short of a proxy that breaks TLS — which `vpngw` does not do.

What DNS blocking *does* remove on a TV device:

- home-screen and banner ads in the tvOS interface and in most other apps
- the ad networks that free/ad-supported streaming apps call
- ad measurement, attribution and telemetry traffic, including Apple's own
- everything a browser on the LAN would have loaded from an ad domain

So: worth turning on, and it makes an Apple TV noticeably quieter — but it will
not remove the ad in front of a YouTube video. Nothing on the network can.

### Lists

There are two kinds of source list, because they end up on different sides of
the block:

- `ADBLOCK_LISTS` — hosts format, or one domain per line. Each entry blocks
  that **exact** hostname. The defaults are StevenBlack's unified list (~78k
  domains) and PersianBlocker's list of Iranian ad and tracking hostnames.
- `ADBLOCK_LISTS_WILD` — Adblock/uBlock filter lists. Only their plain
  `||domain^` rules are taken, and each blocks the domain **and every
  subdomain**. The default is PersianBlocker's main list. Rules with options
  (`$third-party`), paths or exceptions are ignored — DNS sees only a name, so
  it cannot honour them, and obeying them anyway would take whole sites down.

A weekly systemd timer refreshes both, and `vpngw ads update` does it on
demand. A download that fails keeps the previous copy rather than emptying the
blocklist.

On top of the downloads there are two built-in lists, both blocked with every
subdomain:

- `ADBLOCK_TV=yes` (the default) — Apple TV, YouTube and smart-TV ad and
  telemetry domains: the Google ad endpoints, `iadsdk.apple.com` and Apple's
  analytics collectors, and the ad networks set-top apps embed.
- `ADBLOCK_IR=yes` (the default) — Iranian ad networks, pop-under networks and
  trackers: Yektanet, Tapsell, Sabavision, Adivery, Clickyab, Najva, Pushe,
  Metrix and the rest. The international lists barely cover these — StevenBlack
  knows three Yektanet hostnames and nothing about the others — which is why ad
  blocking used to look like it was doing nothing on Persian sites. Only
  companies whose whole business is advertising or tracking are listed; sites
  that merely carry ads, such as `aparat.com` or `digikala.com`, are not.

`vpngw ads list` prints all of it.

If you installed `vpngw` before the Persian lists existed, your
`/etc/vpngw.conf` still pins `ADBLOCK_LISTS` to StevenBlack alone, and a config
file wins over the defaults. The next `vpngw ads update` notices that exact old
value and adds the Persian list for you; a list you have edited yourself is
left alone.

### When a list breaks something

```bash
sudo vpngw ads allow imasdk.googleapis.com   # never block it, subdomains too
sudo vpngw ads unallow imasdk.googleapis.com
sudo vpngw ads block ads.example.com         # block it, subdomains too
sudo vpngw ads unblock ads.example.com
```

The allowlist wins over everything: allowed names are stripped out of the
compiled blocklist, and a `server=` line overrides any wildcard block, so a
specific allow beats a broader block.

If a video app stalls on a black screen after turning ad blocking on, the usual
culprit is `imasdk.googleapis.com` — the ad SDK some apps wait for before they
will start playback. Allow it and the app plays again.

### Devices that ignore your DNS setting

```bash
sudo vpngw ads force-dns on
```

Plenty of TVs and consoles ship a hardcoded resolver and quietly ignore whatever
DNS you configure — which means they skip the blocklist entirely and you never
find out. This adds a NAT rule that rewrites any port-53 traffic from the LAN to
this Pi's dnsmasq, so the query is answered here whoever it was addressed to.
Bypassed clients are left alone. It is off by default because it is a DNS
hijack, however benign, and you should know it is on.

It does not catch DNS-over-HTTPS or DNS-over-TLS, which some devices use and
which look like ordinary HTTPS on the wire.

### How it is wired up

Hosts-style downloads become `/var/lib/vpngw/adblock/blocklist.hosts`, loaded
with dnsmasq's `addn-hosts=`; the built-in lists, the wildcards extracted from
the Adblock-style downloads (`blocklist.wildcards`) and `ADBLOCK_DENY` become
`address=/domain/0.0.0.0` lines in `/etc/dnsmasq.d/vpngw-adblock.conf`, which
also covers subdomains. Every name is written for both address families —
verified in a live dnsmasq: with only an A record, dnsmasq answers the A locally
but still forwards the AAAA upstream, so the ad host stays reachable over IPv6
for anyone running with `BLOCK_IPV6=no`.

`vpngw off` removes the drop-in along with the rest; the downloaded lists are
kept so turning it back on needs no network.

## Web dashboard

A small local dashboard — status, live per-client bandwidth, and one-click block/bypass — so you don't need to SSH in to change something.

```bash
sudo vpngw web-passwd     # set a password (prompted, stored PBKDF2-hashed)
sudo vpngw web on         # start it, enabled at boot
sudo vpngw web status
sudo vpngw web off
```

Then open `http://<pi-ip>:8088` from anything on your LAN. It auto-refreshes every 5s.

Notes on how it's built:

- **Python 3 stdlib only** — no Flask, no pip, nothing to keep updated. It's one file.
- **It never touches iptables itself.** Every state change shells out to the `vpngw` CLI with a fixed argument list (no shell interpolation), against an allowlist of six actions, with IPs validated by regex first. The web layer can't express anything the CLI can't.
- **HTTP Basic auth**, PBKDF2-SHA256 with 100k iterations, and it binds to the Pi's LAN IP rather than `0.0.0.0` by default. Set `WEB_BIND` if you want to change that.
- It's plain HTTP on your LAN — fine for a home network, but don't port-forward it to the internet.

Bandwidth comes from a dedicated `VPNGW_ACCT` iptables chain holding target-less counter rules (one per direction per host), which tally bytes and fall through without affecting routing. `vpngw acct` shows the same numbers in the terminal; `vpngw acct reset` zeroes them.

## Sites that must skip the tunnel

```bash
sudo vpngw direct add khabaronline.ir   # this site goes out your normal uplink
sudo vpngw direct list                  # what is direct, and its addresses
sudo vpngw direct del khabaronline.ir
sudo vpngw direct refresh               # re-resolve now
```

Iranian banks, government portals and news sites routinely refuse foreign
addresses, and they refuse them *silently*. Measured on `khabaronline.ir`
through a Danish exit: TCP connects in 0.3s, TLS 1.3 completes and the
certificate verifies, plain HTTP on port 80 answers in 0.59s — and HTTPS
returns **zero bytes** until the browser gives up. The same Pi, same moment,
routed out its own ISP: HTTP 200 in 1.7 seconds. Nothing local is broken,
nothing logs an error, and the page just spins.

`vpngw direct` sends those destinations out your normal uplink while everything
else stays in the tunnel. It applies to every client, unlike `vpngw bypass`,
which takes one whole device off the VPN for everything.

It takes two things, and they are easy to get half-right:

- a **route**, so the kernel hands those packets to your router instead of the
  tunnel — `ip route replace <addr> via $LAN_GATEWAY dev $LAN_IF`
- a **firewall accept above the kill switch**, because the kill switch drops
  anything forwarded that is not headed into the tunnel

A route without the accept is dropped by your own kill switch. An accept
without the route never matches, because the kernel picks the route long before
the `FORWARD` chain runs. `vpngw` installs both, in that order.

It also masquerades that traffic out the uplink, which is less obvious. Without
it a client's packet reaches your router still carrying the client's own LAN
address, so the router sends the reply **straight back to the client** and it
never passes through the Pi. That mostly works, but the return path becomes
invisible here: conntrack never leaves `UNREPLIED`, the return rule never
counts, and there is no way to tell a working route from a broken one.
Masquerading pulls the whole flow back through the Pi, making it symmetric and
observable.

Names are resolved to addresses and cached in `/var/lib/vpngw/direct.ips`,
because routing works on addresses. A DNS lookup that fails keeps the addresses
it already had, rather than dropping the route to a bank because one lookup
timed out. `vpngw-direct-refresh.timer` re-resolves hourly; the cache is *read*
rather than re-resolved at boot, since `vpngw on` can easily run before DNS
works.

Two things worth knowing:

- **A subdomain is not covered by its parent.** These are addresses, not
  domains. If a site also serves from `www.` on a different address, add that
  name too.
- **Adding a site drops its existing connections** (`conntrack`), because they
  still carry the old tunnel path and would keep failing until they expired.

## Bringing the tunnel up

`VPN_RESTART_CMD` is the one command `vpngw` will run to connect your VPN:

```bash
VPN_RESTART_CMD="xvpn connect <id>"
```

If X-VPN refuses to reconnect while a stale session is active, disconnect
first. This example lets X-VPN select the fastest server and protocol each
time. The exit country can change.

```bash
VPN_RESTART_CMD="timeout 8 xvpn disconnect >/dev/null 2>&1 || true; timeout 60 xvpn c -f -p AUTO"
```

`vpngw on` runs it whenever the tunnel is down, and waits up to
`VPN_CONNECT_WAIT` seconds (60 by default) for the interface to appear, trying
the command a second time halfway through in case the VPN daemon was not
listening yet. Since `vpn-gateway.service` runs `vpngw on` at boot, this is what
gets the VPN back after a reboot. Set `VPN_CONNECT_ON_START=no` if you would
rather connect the VPN yourself.

This matters more than it looks. A VPN client's own systemd unit usually starts
only its *daemon* — X-VPN's `ExecStart` is `xvpn serve` and nothing else — and
the daemon has no saved session to reconnect to, so on its own the tunnel never
comes back after a reboot. The watchdog below cannot cover that case either: it
deliberately does nothing while the gateway is off, so if `vpngw on` never ran,
the one thing that knows how to reconnect stays silent. `vpngw on` connecting
the tunnel itself is what breaks that circle.

## Watchdog

The kill switch stops leaks when the tunnel dies, but it won't bring the tunnel back. That's what the watchdog is for.

```bash
sudo vpngw watchdog on
sudo vpngw watchdog status
sudo vpngw watchdog off
```

It runs every 60s via a systemd timer and pings `WATCHDOG_PING_HOST` **through** `VPN_IF` — an interface being "up" doesn't mean it's carrying traffic, so this catches a half-dead tunnel that an interface check would miss. If ping fails, it tries HTTPS through the tunnel using Cloudflare’s trace endpoint with a fixed address and TLS hostname verification. After `WATCHDOG_FAILS_BEFORE_ACTION` consecutive failures it runs the same `VPN_RESTART_CMD` and rechecks connectivity before reporting recovery.

Left empty, the watchdog still detects and logs outages but won't act. `WATCHDOG_COOLDOWN` (default 120s) prevents restart loops while a slow VPN is still connecting, and the watchdog does nothing at all while the gateway is off — it guards a running gateway, it does not start one.

`vpngw test` compares valid IPv4 addresses from both interfaces using ipify, with the DNS-independent Cloudflare probe as a fallback. It reports DNS success only when the LAN resolver returns an IPv4 answer for example.com.

Check what it's been doing with `vpngw watchdog status`, which includes the recent journal entries.

## What `on` actually does

1. `net.ipv4.ip_forward=1`, ICMP redirects off, loose reverse-path filtering (traffic enters and leaves on different interfaces).
2. Creates dedicated iptables chains `VPNGW_FWD`, `VPNGW_IN`, `VPNGW_OUT`, `VPNGW_NAT` (plus `VPNGW_FWD6` and `VPNGW_DNAT`) so your existing rules are never flushed:
   - MASQUERADE for `LAN_CIDR` leaving `VPN_IF`
   - MSS clamping so TCP survives the tunnel's smaller MTU
   - **drop LAN traffic not headed for the tunnel** (the kill switch), placed above the established/related accept so existing flows die with the tunnel too
   - accept established/related + LAN→tunnel
   - drop the Pi's own DNS queries to the upstream resolvers if they'd leave outside the tunnel
   - drop all IPv6 forwarding from the LAN
3. Writes `/etc/dnsmasq.d/vpngw.conf` and starts dnsmasq, listening on the Pi's LAN IP and forwarding to `UPSTREAM_DNS` over the tunnel, with caching and `filter-AAAA`.
4. If `ADBLOCK=yes`, writes `/etc/dnsmasq.d/vpngw-adblock.conf` first, so the same dnsmasq start picks up the blocklist — and, if `ADBLOCK_FORCE_DNS=yes`, adds a `VPNGW_DNAT` chain in nat `PREROUTING` that redirects client DNS to the Pi.

`off` unhooks and deletes those chains, removes both dnsmasq drop-ins, stops dnsmasq, and sets `ip_forward=0`.

## Kill switch

`KILL_SWITCH=yes` (default) installs `-i eth0 ! -o xvpn-tun0 -j DROP` in the FORWARD chain, so if `xvpn-tun0` disappears or drops, client packets are dropped instead of falling back to your plain uplink. Clients go dark rather than leaking. Set it to `no` in `/etc/vpngw.conf` if you'd rather they fall back to the normal WAN path — note that with a single-interface Pi that means hairpin NAT back out `eth0`.

That rule sits **above** the `RELATED,ESTABLISHED` accept, and the position is the whole point. A connection opened while the tunnel was up stays ESTABLISHED after the tunnel dies, so with the accept first, only *new* connections are stopped — every flow already open matches the accept and is forwarded out `eth0` in the clear. Same reason the per-client blacklist drops sit above the accept.

It used to be below. In practice that was usually masked: `MASQUERADE` (unlike a plain `SNAT`) registers device and address notifiers that destroy the conntrack entries bound to an interface, so when `xvpn-tun0` goes down the entries that would have been waved through are flushed a moment earlier, and the packets arrive as `NEW` and hit the drop. That is a NAT side effect, not a property of the ruleset — swap `MASQUERADE` for `SNAT`, or hit a path where the flush doesn't fire, and established flows leak out the uplink with the tunnel's stale source address. Verified both ways in network namespaces: with the drop below the accept the payload is readable on the uplink wire, with it above the same packets are dropped. The point of the ordering is that the guarantee comes from the rules rather than from what the NAT layer happens to clean up.

`vpngw doctor` checks this ordering explicitly.

The kill switch is passive: rules are keyed by interface name, so a VPN reconnect resumes working automatically with no need to re-run `vpngw on`. Connections that were open when the tunnel dropped stay broken after it comes back, since their conntrack entries hold the old tunnel's SNAT — they die on their own and clients reconnect.

`DNS_LEAK_GUARD=yes` extends this to the Pi's own resolver traffic — queries to `UPSTREAM_DNS` are dropped unless they leave via the tunnel. One caveat: if the Pi's own `/etc/resolv.conf` points at one of those same servers, the Pi loses DNS while the tunnel is down. `vpngw on` warns you if it detects this; either point `/etc/resolv.conf` at `127.0.0.1` (dnsmasq) or set `DNS_LEAK_GUARD=no`.

This also assumes your VPN client puts the Pi's **default route** through the tunnel — that's what carries dnsmasq's upstream queries. If your client uses per-app or policy routing instead, the guard will block them; check with `ip route get 1.1.1.1` while connected.

## Config reference (`/etc/vpngw.conf`)

| Key | Meaning |
|-----|---------|
| `LAN_IF` | Pi's ethernet interface, e.g. `eth0` |
| `LAN_CIDR` | LAN subnet, e.g. `192.168.1.0/24` |
| `LAN_GATEWAY` | your router — required for `bypass`, auto-detected when possible |
| `VPN_IF` | tunnel interface, e.g. `xvpn-tun0` |
| `UPSTREAM_DNS` | space-separated resolvers dnsmasq forwards to |
| `KILL_SWITCH` | `yes` / `no` |
| `DNS_LEAK_GUARD` | block the Pi's own upstream DNS outside the tunnel |
| `BLOCK_IPV6` | `yes` / `no` |
| `BLOCK_IPS` | space-separated IPs/CIDRs denied entirely (use `vpngw block`) |
| `BYPASS_IPS` | space-separated IPs/CIDRs that skip the tunnel (use `vpngw bypass`) |
| `BLOCK_USERS` | local accounts whose outbound traffic is dropped (use `vpngw user-block`) |
| `SSH_PORT` | exempted from user blocks so live sessions survive |
| `DNS_CACHE_SIZE` | dnsmasq cache entries |
| `ADBLOCK` | `yes` / `no` — answer ad domains with `0.0.0.0` (use `vpngw ads on`) |
| `ADBLOCK_TV` | include the built-in Apple TV / YouTube / smart-TV ad list |
| `ADBLOCK_IR` | include the built-in Iranian ad-network / tracker list |
| `ADBLOCK_LISTS` | space-separated hosts-format blocklist URLs, refreshed weekly |
| `ADBLOCK_LISTS_WILD` | space-separated Adblock-format list URLs; their `\|\|domain^` rules become wildcards |
| `ADBLOCK_ALLOW` | domains never blocked, subdomains included (use `vpngw ads allow`) |
| `ADBLOCK_DENY` | extra domains to block, subdomains included (use `vpngw ads block`) |
| `ADBLOCK_FORCE_DNS` | redirect client port-53 traffic to this Pi (use `vpngw ads force-dns`) |
| `DNSMASQ_SERVICE` | systemd unit name for dnsmasq |
| `DIRECT_DESTS` | domains/IPs that skip the tunnel for every client (use `vpngw direct`) |
| `VPN_RESTART_CMD` | command that connects the VPN, e.g. `xvpn connect <id>` |
| `VPN_CONNECT_ON_START` | `vpngw on` runs it when the tunnel is down (this is what reconnects after a reboot) |
| `VPN_CONNECT_WAIT` | seconds `vpngw on` waits for the tunnel after running it |
| `WATCHDOG_PING_HOST` | pinged through the tunnel to prove it carries traffic |
| `WATCHDOG_FAILS_BEFORE_ACTION` | consecutive failures before reconnecting |
| `WATCHDOG_COOLDOWN` | seconds after a restart before checking again |
| `WEB_PORT` / `WEB_BIND` / `WEB_USER` | dashboard listener and username |
| `BYPASS_TABLE` / `BYPASS_PRIO` | routing table id and `ip rule` priority used for bypass |

## Troubleshooting

**dnsmasq won't start** — something else owns port 53. On a Pi that's usually `systemd-resolved`:

```bash
sudo systemctl disable --now systemd-resolved
sudo rm -f /etc/resolv.conf && echo "nameserver 1.1.1.1" | sudo tee /etc/resolv.conf
```

**Clients have no internet** — `sudo vpngw status`. If the tunnel line is red, the VPN is down and the kill switch is doing its job; reconnect the VPN.

**Slow or stalled HTTPS on clients** — an MTU issue. MSS clamping is already on; if it persists, lower the tunnel MTU: `sudo ip link set xvpn-tun0 mtu 1400`.

**The Pi itself isn't going through the VPN** — that's your VPN client's routing, not this script. `vpngw` only handles forwarded traffic from other devices.

**Watch what's flowing** — `sudo watch -n1 iptables -vnL VPNGW_FWD` shows live packet counts per rule; a climbing DROP counter means traffic is being blocked.

**One device lost internet right after `bypass` or `unbypass`, everything else is fine** — its already-open connections were stranded by the path change, not blocked. Check with `sudo vpngw acct`: if that client still shows bytes moving in both directions, forwarding is healthy and it is only the old connections that are dead. Installing `conntrack` makes `vpngw` clear them automatically; otherwise restart the networking on that device, or just wait for the apps to give up and reconnect.

**A bypassed client is still going through the VPN** — `sudo vpngw clients`. If it says "no ip rule active", the policy route didn't install; the usual cause is that `LAN_GATEWAY` couldn't be auto-detected. Set it explicitly in `/etc/vpngw.conf` and run `sudo vpngw restart`. Confirm with `ip rule show priority 100` and `ip route show table 51`.

**Ad blocking isn't doing anything on one device** — it is almost certainly not
using the Pi for DNS. Check with `sudo vpngw ads test doubleclick.net` (that
tests the Pi itself, and should say `0.0.0.0`), then on the device set its DNS to
the Pi, or run `sudo vpngw ads force-dns on` to stop it choosing.

**A video app shows a black screen since turning ad blocking on** — allow the ad
SDK it waits for: `sudo vpngw ads allow imasdk.googleapis.com`. For anything
else, find the domain in `sudo vpngw ads list` and allow it the same way.

**An Iranian site hangs forever but everything else works** — it is refusing
your VPN's exit address. Confirm it with `curl -sS -o /dev/null -w '%{http_code}\n'
--max-time 20 https://thesite.ir/`: a hang ending in `000` here while other
sites return `200` is the signature. Fix it with
`sudo vpngw direct add thesite.ir`.

**Nothing comes back after a reboot** — check `systemctl is-enabled vpn-gateway.service` first (`sudo vpngw enable-boot` if it says disabled), then make sure `VPN_RESTART_CMD` is set in `/etc/vpngw.conf`. Without it the firewall rules come up at boot but the tunnel never does, so the kill switch blocks every client and it looks like the whole thing failed.

**You cannot see what happened at boot** — Raspberry Pi OS keeps the journal in RAM to spare the SD card, so every log from before the last few hours is gone and `journalctl -b` cannot reach back to boot. It ships as `/usr/lib/systemd/journald.conf.d/40-rpi-volatile-storage.conf` with `Storage=volatile`. To keep logs across reboots:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nStorage=persistent\nSystemMaxUse=200M\n' |
    sudo tee /etc/systemd/journald.conf.d/50-persistent.conf
sudo systemctl restart systemd-journald
sudo journalctl --flush
```

The `--flush` matters: restarting journald picks up the new setting but does not
move what is already in `/run`, so without it `/var/log/journal` stays empty and
you lose the current boot anyway. Check it took with `du -sh /var/log/journal`.

**Something's stuck** — `sudo vpngw off` is always safe and fully reverses everything; it never touches rules it didn't create.

## Notes

- The Pi does not run DHCP, so nothing on your network changes until you manually repoint a device. If you'd rather push the Pi as gateway/DNS to everyone, do it from your access point's DHCP settings instead.
- Rules are not persisted to disk. Reboots start clean unless you ran `vpngw enable-boot`.
- Requires `iptables` (works with both legacy and nft backends via the `iptables` wrapper).

## Repo layout

```
vpngw                 the CLI — gateway, rules, doctor, scan, watchdog
vpngw-web             the dashboard (Python 3 stdlib, single file)
install.sh            installer: deps, binaries, systemd units, config
systemd/
  vpn-gateway.service     the gateway itself
  vpngw-watchdog.service  one watchdog check
  vpngw-watchdog.timer    runs the check every 60s
  vpngw-direct-refresh.service  re-resolve the sites that skip the tunnel
  vpngw-adblock-update.service  refresh the ad blocklists
  vpngw-adblock-update.timer    runs the refresh weekly
  vpngw-web.service       the dashboard
examples/
  vpngw.conf.example      fully-commented config reference
README.md
LICENSE
```

## Uninstall

```bash
sudo vpngw off
sudo vpngw web off
sudo vpngw watchdog off
sudo vpngw ads off
sudo systemctl disable vpn-gateway 2>/dev/null
sudo rm -f /usr/local/sbin/vpngw /usr/local/sbin/vpngw-web \
           /etc/systemd/system/vpn-gateway.service \
           /etc/systemd/system/vpngw-watchdog.{service,timer} \
           /etc/systemd/system/vpngw-adblock-update.{service,timer} \
           /etc/systemd/system/vpngw-web.service \
           /etc/vpngw.conf /etc/vpngw.passwd \
           /etc/dnsmasq.d/vpngw.conf /etc/dnsmasq.d/vpngw-adblock.conf
sudo rm -rf /var/lib/vpngw
sudo systemctl daemon-reload
```

`dnsmasq` itself is left installed since other things may depend on it; remove it separately if you don't need it.

## Contributing

Issues and PRs welcome — this started as a single-Pi setup so edge cases from other network layouts (multiple LAN interfaces, non-systemd inits, nftables-only systems) are genuinely useful to hear about.

## License

MIT — see [LICENSE](LICENSE).
