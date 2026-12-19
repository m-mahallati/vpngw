#!/usr/bin/env bash
# Offline regression tests for vpngw diagnostics. No host commands or network used.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VPNGW_CONF=/dev/null
export VPNGW_CONF
# Source definitions without executing the CLI dispatcher.
source <(sed '/^case "${1:-status}" in/,$d' "$ROOT/vpngw")

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$*"; }
contains() { [[ "$1" == *"$2"* ]] || fail "expected output to contain: $2"; }

# Replace system-facing functions/commands with deterministic shell mocks.
VPN_IF=tun-test
LAN_IF=lan-test
LAN_IP=192.0.2.2
WATCHDOG_PING_HOST=192.0.2.1
resolve_settings() { :; }
iface_up() { [[ "$1" == "$VPN_IF" ]]; }
state_is_on() { return 0; }

curl_mode=valid
curl() {
    case "$curl_mode" in
        valid) [[ "$*" == *"--interface tun-test"* ]] && printf '198.51.100.8\n' || printf '203.0.113.9\n' ;;
        empty) : ;;
        health_ok) [[ "$*" == *"--interface tun-test"* ]] && printf '198.51.100.8\n' || return 22 ;;
        health_bad) return 28 ;;
        tunnel_only) [[ "$*" == *"--interface tun-test"* ]] && printf '198.51.100.8\n' || return 28 ;;
        invalid) printf '999.1.1.1\n' ;;
        fallback)
            if [[ "$*" == *"www.cloudflare.com/cdn-cgi/trace"* ]]; then
                [[ "$*" == *"--interface tun-test"* ]] && printf 'fl=abc\nip=198.51.100.8\n' || printf 'ip=203.0.113.9\n'
            else
                return 28
            fi
            ;;
    esac
}
dig_mode=valid
dig() {
    case "$dig_mode" in
        timeout9) printf ';; connection timed out; no servers could be reached\n'; return 9 ;;
        empty) return 0 ;;
        valid) printf '93.184.216.34\n'; return 0 ;;
    esac
}
ping() { return 1; }

run_test() { cmd_test 2>&1; }

dig_mode=timeout9; out="$(run_test)";
[[ "$out" != *'DNS via'* ]] || fail 'dig timeout text with exit 9 was accepted'
pass 'DNS timeout text and nonzero exit rejected'

dig_mode=empty; out="$(run_test)"; [[ "$out" != *'DNS via'* ]] || fail 'empty dig answer was accepted';
pass 'empty DNS answer rejected'

dig_mode=valid; out="$(run_test)"; contains "$out" 'DNS via';
pass 'valid A answer accepted'

curl_mode=empty; out="$(run_test)"; contains "$out" 'could not confirm';
pass 'missing exit IP comparison rejected'

curl_mode=tunnel_only; out="$(run_test)"; contains "$out" 'could not confirm';
pass 'missing direct IP alone rejects exit comparison'

curl_mode=invalid; out="$(run_test)"; contains "$out" 'could not confirm';
[[ "$out" != *'exit IP via tun-test   999.1.1.1'* ]] || fail 'invalid IPv4 accepted'
pass 'invalid IPv4 rejected'

curl_mode=fallback; out="$(run_test)"; contains "$out" '198.51.100.8'; contains "$out" '203.0.113.9';
contains "$out" 'tunnel is carrying traffic to a different exit IP'
pass 'Cloudflare trace ip= fallback accepted'

# A ping failure must not veto a successful HTTPS probe bound to the tunnel.
curl_mode=health_ok
tunnel_healthy && pass 'bound HTTPS success permits tunnel health despite ping failure' || fail 'HTTPS success was rejected when ping failed'
curl_mode=health_bad
tunnel_healthy && fail 'tunnel health passed when HTTPS and ping both failed' || pass 'both HTTPS and ping failures reject tunnel health'
