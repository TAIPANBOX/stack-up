#!/usr/bin/env bash
#
# stack-up: run the open TAIPANBOX agent-governance stack locally, natively,
# with no Docker, and open its money-plane dashboard in your browser.
#
# One command builds (or reuses) the service binaries from source, starts them
# on a fixed loopback port map, waits for each to report healthy, prints a
# one-click dashboard link, and holds until you press Ctrl-C, at which point it
# stops cleanly with no orphaned processes.
#
# What it starts by default (everything binds 127.0.0.1 only):
#
#   tokenfuse-gateway   :4100   budget-enforcement proxy (Anthropic Messages API)
#   tokenfuse-cloud     :8080   money-plane control API (a key minted per run)
#   dashboard           :3000   the money-plane dashboard (static, in a browser)
#   wardryx             :8090   policy decision point (seeded demo policy)
#   keyryx              :4340   key custody: wardryx's approval key (with wardryx)
#   keyryx witness      :4341   reads the event streams, writes none of them; its
#                       findings go to ~/.stack-up/keyryx/alerts/keyryx.ndjson,
#                       which heraldyx reads (and a console can, read only)
#   idryx               :8081   identity/access graph (its own :8080 collides)
#   heraldyx            no port the notifier, reading the shared event log and
#                       writing what it WOULD mail to ~/.stack-up/mail.txt
#   scopyx              :4300   governed web egress: agents fetch THROUGH it, and
#                       every destination is decided by wardryx before anything
#                       leaves. ./up.sh makes one call through it, to the cloud
#                       metadata address, which is refused on its address before
#                       a packet leaves the machine. Read the refusal in
#                       ~/.stack-up/events/scopyx.ndjson, and the alert it
#                       raised in ~/.stack-up/mail.txt
#
# It also installs the five tools that are NOT servers, because "bring it up"
# cannot mean "start a daemon" for a thing that runs once and exits. For these,
# up means: the executable is where the rest of the stack looks for it, and its
# store exists. They are installed, not started:
#
#   qryx                crypto inventory (scans a path on demand)
#   mockryx             fire drills (fires at a gateway on demand)
#   engram-mcp          agent memory over ~/.taipan/engram.engram (stdio MCP)
#   verdryx             output quality over ~/.taipan/verdryx.db
#   agent-conform       the on-box chain verifier: `agent-conform watch-dir`
#                       over ~/.stack-up/events, run by the `chain-verify`
#                       routine (routines.sh), writes only its own
#                       agent-conform.ndjson (a chain_broken alert on the bus)
#                       and a state file under ~/.stack-up/routines
#
# After the demo above has run, it also seals a record of what every plane
# did, because "bring it up" for a governed stack ought to end with something
# provable rather than a promise that the logs were fine:
#
#   trailryx-node       none    the record plane. Reads every *.ndjson file
#                       under ~/.stack-up/events, maps what it can into a
#                       sealed, offline-verifiable ledger under
#                       ~/.stack-up/records, and counts by name what it could
#                       not map. Read it back with `trailryx-node read --data
#                       ~/.stack-up/records --all`; check a pack of it offline
#                       with `trailryx-verify`, no network and no config.
#
# Flags:
#   --only money        just the money plane (gateway + cloud + dashboard)
#   --no-dashboard      skip building/serving the dashboard
#   --no-demo           do not seed any demo dataset into cloud (the short
#                       seed, or the fleet below if --with demo-fleet is set)
#   --with demo-fleet   seed a richer, labeled-as-demo fleet (a dozen-plus
#                       agents, cache/router savings, a budget breach, a caught
#                       runaway) into cloud instead of the short seed above
#   --no-tools          skip the five installed-not-started tools above
#   --no-notify         skip heraldyx, the notifier. It sends no mail here in
#                       any case: on this launcher it is pinned to file mode
#                       and writes what it WOULD send to
#                       ~/.stack-up/mail.txt, so you can read the alerts the
#                       stack would have sent you without a mail server and
#                       without anything leaving the machine
#                       Their stores are created EMPTY and never seeded: they
#                       are persistent files the rest of the stack reads as
#                       real, and an empty plane that says so beats demo rows
#                       that cannot be told apart from a customer's own.
#   --no-egress         skip scopyx, the web-egress enforcement point. It binds
#                       loopback and fetches nothing unless asked; the one call
#                       ./up.sh makes through it is refused before any packet
#                       leaves, so it reaches the network never.
#   --with-delegation   also start vouchryx, the delegation-token service, and
#                       open the gateway's delegation door against it. Opt-in
#                       because it mints keys and adds a plane; without it the
#                       door stays shut and a chain reaching the PDP is one the
#                       CALLER asserted rather than one anybody proved.
#   --with-finops       also start costcrew, the FinOps console, wired to this
#                       launcher's bus and minting its agents under the same
#                       trust domain the record plane is given, so what it
#                       emits is sealed rather than refused.
#   --with-typed        also start typryx, a typed-answer service (a choice, a
#                       score, or a yes/no, each with a probability, instead of
#                       a sentence a policy cannot threshold), and tokenfuse's
#                       own mcp-broker subcommand fronting it so an agent can
#                       reach it through the same credential-broker door the
#                       rest of the estate uses. Opt-in add-on: without the
#                       flag the stack behaves exactly as before. Runs with
#                       TYPRYX_BACKEND=stub, free and deterministic, never a
#                       paid or external call; its journal is on the shared
#                       event bus now that agent-passport registers its four
#                       event types (SPEC 6.2), and its ledger stays under its
#                       own directory. tokenfuse is not modified for this:
#                       the broker is wired by configuration only. See
#                       README.md, "Typed answers: choose where your data
#                       goes".
#   --typed-mode <m>    choose where typryx's data goes (implies --with-typed
#                       unless off). jev: the named fields of each question go
#                       to TypeSafe AI's hosted typed-decision API, with the key
#                       read by typryx from --typed-key-file. own-model: your
#                       own OpenAI-compatible model server (for example an
#                       Ollama or vLLM on your own hardware); questions go only
#                       to --typed-model-url. off: typryx is not started. Not
#                       given: today's behaviour (nothing without --with-typed,
#                       the stub backend with it).
#   --typed-key-file <path>     a FILE holding the key, never the key itself.
#                       Required with jev, optional with own-model. This
#                       launcher only checks the file is not blank and hands
#                       typryx the path: it never reads the key's bytes, and
#                       prints only the path.
#   --typed-model-url <url>     own-model only: the server's base URL, ending in
#                       /v1 (for example http://127.0.0.1:11434/v1)
#   --typed-model <name>        own-model only: the model name the server knows
#   --typed-training    also keep typryx's opt-in local training log (off
#                       unless given; needs typryx to run, so --with-typed or
#                       a --typed-mode of jev or own-model; needs typryx
#                       v0.3.0 or newer). Sets TYPRYX_TRAINING_DIR to a private
#                       (0700) directory under this launcher's own state, next
#                       to the ledger. The log stays on this machine; it holds
#                       the question fields a template lets through and never a
#                       backend's answer. README.md shows the export.
#   --typed-risk-signal also run `typryx wardryx-proxy` and point the MCP
#                       broker (and only the broker) at it, so a brokered tool
#                       call reaches wardryx with typryx's risk answer attached
#                       as a signal a `hold_if_signal` policy can read, and a
#                       tool call nothing grants is held for a person. Off
#                       unless given; refused (exit 2) unless typryx is going to
#                       run (--with-typed, or --typed-mode jev or own-model)
#                       and wardryx is (not --only money). Each brokered call
#                       costs one ask of the SAME backend, and under jev that
#                       sends the call's tool name, arguments and target to
#                       TypeSafe AI: --typed-plan says so before anything
#                       starts. It also seeds one wardryx rule that holds a
#                       brokered call the signal never reaches (invariant 28;
#                       README.md shows how to write your own).
#   --run-budget-ceiling <usd>
#                       the most any ONE run may be granted when its budget
#                       comes from the caller's header, a policy default or the
#                       built-in default: sets the gateway's
#                       TOKENFUSE_MAX_RUN_BUDGET_USD. Default 5.00, which is
#                       tokenfuse's own default budget, so an ordinary run is
#                       unchanged and only a larger caller-declared budget is
#                       clamped. A positive decimal, at most six decimals;
#                       anything else exits 2 before anything is built. Needs a
#                       gateway built from tokenfuse v1.5.0 or newer.
#   --repin-record-key  moves the record seal's pin (TRAILRYX_KEYRYX_KID) to custody's
#                       active trailryx-root key, after a rotation. Without it the pin
#                       is kept while it is the active key, and a rotated-past pin is
#                       refused with the reason (invariant 31). Needs keyryx to run.
#   --without-keyryx    turns keyryx off. keyryx is part of every install: custody
#                       signs each sealed record's root under trailryx-root and the
#                       witness reads the record (invariant 30). With this flag the
#                       record pack is UNSIGNED, which is the weaker setting, and
#                       the closing output says so.
#   --firewall <mode>   the agent firewall in every gateway start (tokenfuse's
#                       TOKENFUSE_FIREWALL): enforce (the default), shadow (writes
#                       what it would refuse and refuses nothing) or off. Any other
#                       word exits 2 at argument parsing, before anything is built.
#                       README.md, "The agent firewall", says what enforce refuses.
#   --pii <mode>        tokenfuse's PII masks on every gateway start
#                       (TOKENFUSE_DLP_PII) and on the MCP broker start
#                       (TOKENFUSE_MCP_DLP_PII): shadow (the default: the gateway
#                       adds an x-fuse-dlp header and the broker logs a warning,
#                       each with the count and kinds of personal data found;
#                       nothing is refused and no event or trace row is written),
#                       mask, block or off. Any other
#                       word exits 2 at argument parsing, before anything is built.
#                       README.md, "The PII masks", says what each mode does.
#   --plan              resolve every choice above, print what would start and
#                       what would leave this machine (paths, never key
#                       contents), and exit before building or starting
#                       anything. A bad choice is refused here, exit 2.
#   --typed-plan        the same thing, under its first name
#   --force-install     replace binaries another tool installed (default: leave
#                       them alone and use them as they are)
#   --workspace <dir>   look here for sibling checkouts (--from-main only; a default build
#                       clones the pinned release tags instead)
#   --from-main         build sibling or main checkouts instead of the pinned release
#                       tags. A developer switch: its build is not a release, and
#                       the run says so at the top
#                       (default: the directory this repo sits in)
#   -h, --help          show this and exit
#
# Environment:
#   STACK_UP_CLOUD_KEY  your own key for tokenfuse-cloud instead of the one
#                       minted fresh each run: 16 to 128 characters from
#                       A-Z a-z 0-9 . _ ~ -  (anything else exits 2 before
#                       anything is built). It is the cloud's admin key here,
#                       and the gateway, the demo seed and the dashboard link
#                       all use it.
#
# This is a local sandbox and a dev quickstart, not a production deployment.
# See README.md for the security notes and how to send it real traffic.
#
# Apache-2.0. Part of https://github.com/TAIPANBOX

set -uo pipefail

# --------------------------------------------------------------------------
# Constants and layout
# --------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

GH="https://github.com/TAIPANBOX"

STACK_UP_HOME="${STACK_UP_HOME:-$HOME/.stack-up}"

# The stack's PUBLISHED home. Not ours: the `taipan` deploy CLI writes it and
# every consumer of the stack reads it, so this is the one directory an
# installer must land in to be discoverable. `~/.stack-up` below stays what it
# always was - this script's own private state (logs, pids, clones, build
# stamps), none of which anyone else is meant to read.
#
# This is why binaries live here rather than under `~/.stack-up/bin`: the tools
# in wave 2 are not servers with a port to connect to, they are executables
# something else has to FIND, and the lookup is a fixed path. `qryx` in
# particular is looked up at exactly `~/.taipan/bin/qryx` with no environment
# override and no PATH search, so an install anywhere else is an install
# nobody can see.
#
# TAIPAN_HOME is honoured here so the whole layout can be pointed at a scratch
# directory in a test. Consumers hardcode `~/.taipan`, so overriding it is a
# testing affordance, not a supported deployment layout.
TAIPAN_HOME="${TAIPAN_HOME:-$HOME/.taipan}"
BIN_DIR="$TAIPAN_HOME/bin"
VENV_DIR="$TAIPAN_HOME/venv"
ENGRAM_DB="$TAIPAN_HOME/engram.engram"
VERDRYX_DB="$TAIPAN_HOME/verdryx.db"

EVENTS_DIR="$STACK_UP_HOME/events"
LOGS_DIR="$STACK_UP_HOME/logs"
PIDS_DIR="$STACK_UP_HOME/pids"
REPOS_DIR="$STACK_UP_HOME/repos"
# Build-freshness stamps and the checksum of every file we installed. These
# used to sit next to the binaries; they moved because `taipan` stamps its own
# builds with the SAME `.marker-<name>` filenames in that same directory, so
# sharing it would have each installer silently validating the other's build.
MARKERS_DIR="$STACK_UP_HOME/markers"
# keyryx's state (invariants 23 and 30): custody and the witness each get their own data
# directory and their own root key, the wardryx key file is the bearer key wardryx
# presents to custody, and the record-seal credential is the bearer the record plane
# presents to custody when it asks for a root's signature. The root keys and the
# record-seal credential are minted once and kept, so a root signed in one run still
# verifies in the next. The wardryx bearer is minted for each run.
KEYRYX_DIR="$STACK_UP_HOME/keyryx"
KEYRYX_CUSTODY_DIR="$KEYRYX_DIR/custody"
KEYRYX_WITNESS_DIR="$KEYRYX_DIR/witness"
# The witness's findings (invariant 32): a directory of their own, neither the bus the
# witness reads nor its data directory, which holds its keys and its log. heraldyx reads
# the file; nothing else here writes it. Named keyryx.ndjson because that stem is the one
# heraldyx v0.8.0 reads as source keyryx (invariant 14).
KEYRYX_ALERTS_DIR="$KEYRYX_DIR/alerts"
KEYRYX_ALERTS_FILE="$KEYRYX_ALERTS_DIR/keyryx.ndjson"
# Custody's own stream (keyryx v0.2.0 refuses to start without it): key_rotated and key_revoked,
# written when an operator runs `keyryx admin rotate|revoke`. On the bus, where heraldyx v0.10.0
# reads keyryx-custody.ndjson as source keyryx.
KEYRYX_CUSTODY_EVENTS="$EVENTS_DIR/keyryx-custody.ndjson"
KEYRYX_CUSTODY_ROOT_KEY_PATH="$KEYRYX_DIR/custody-root.key"
KEYRYX_WITNESS_ROOT_KEY_PATH="$KEYRYX_DIR/witness-root.key"
KEYRYX_POLICY_PATH="$KEYRYX_DIR/policy.json"
KEYRYX_WARDRYX_KEY_PATH="$KEYRYX_DIR/wardryx.key"
KEYRYX_TRAILRYX_KEY_PATH="$KEYRYX_DIR/trailryx.key"
# ---- THE PIN TABLE (invariant 29) -----------------------------------------
#
# The one place a component's release is written down. Every component this
# launcher builds is checked out at the release tag on its line and at the commit
# that tag names, and pinned_repo refuses any checkout that is not that commit. A
# branch moves under the launcher without telling it; a tag and its commit do
# not. Moving a component is changing its line here and nothing else.
#
# Each line was read from the repository's own remote on 2026-10-19: git
# ls-remote --tags, the peeled commit of the tag. scripts/pins-are-release-tags.sh
# holds the format. keyryx's releases have been container images with no binary, so its
# commit is built here with go build, and this launcher runs no containers. The digest a
# release pins is the commit its tag names (invariant 29).
#
# verdryx published its first release, v0.1.0, on 2026-10-19, and is pinned like every
# other component since. It is a Python tool, installed into a venv from its pinned
# checkout (install_py_tool), as engram is.
#
# On 2026-10-28 nine Go components moved to their go1.27.3 patch releases (keyryx v0.1.3,
# wardryx v2.4.1, vouchryx v0.6.1, idryx v1.3.1, heraldyx v0.8.2, scopyx v1.1.1, typryx v0.5.1,
# qryx v1.1.1, mockryx v0.3.1), each commit read again with git ls-remote. A release whose
# go.mod names toolchain go1.27.2 is built here with that toolchain, which carries
# GO-2026-6809 in crypto/x509. costcrew v0.10.0 and agent-stack-go v2.0.1 have no newer
# release and are unchanged.
#
# On 2026-11-07 wardryx moved to v2.6.0 and tokenfuse to v1.23.0, each commit read again with
# git ls-remote: the tool hold (invariant 34) is wardryx's when_no_grant and the broker saying
# why it held. scripts/tool-hold-is-seeded.sh holds these two as a floor.
#
# On 2026-11-23 every line moved to its repository's latest release, each commit read again with
# git ls-remote (the peeled commit of the tag). Each of the eleven Go releases names toolchain
# go1.27.4 in its go.mod (read at its tag), so the GO-2026-6859 fix in net/http is built in.
# No release between the old and the new pin needs a setting this launcher does not already
# pass: the release notes were read for each step, and every new setting they name is optional
# with a default that keeps the behaviour this launcher relies on.
#
# On 2026-11-27 eight lines moved again, each commit read again with git ls-remote (keyryx v0.2.0,
# tokenfuse v1.27.0, vouchryx v0.9.0, heraldyx v0.10.0, costcrew v0.11.0, trailryx v1.7.0, qryx v1.2.1,
# verdryx v0.4.0). keyryx v0.2.0 refuses to start without KEYRYX_EVENTS, its own stream
# (keyryx-custody.ndjson on the bus, which heraldyx v0.10.0 reads as source keyryx), and serves
# rotation and revocation only on an admin socket under KEYRYX_DATA. Later the same day tokenfuse
# moved to v1.27.1 (6d4ec48, read with git ls-remote), which changes only the published contract:
# ReplayEvent.on_behalf_of carries maxItems 32 (agent-passport SPEC 5.1).
# On 2026-12-09 tokenfuse moved to v1.28.0 (f4ca99ee, the peeled commit, read with git ls-remote; published
# 2026-12-05) and keyryx to v0.2.1 (f4716603, read the same way; published 2026-12-02). Both are read from their
# release notes; no setting this launcher passes changes meaning.
pin_of() {
  case "$1" in
    keyryx)         echo "v0.2.1 f47166039c4028c638d28899e356e42a7b73570e" ;;
    tokenfuse)      echo "v1.28.0 f4ca99eead59e2c957290f3acd209f19b7a2b5dc" ;;
    wardryx)        echo "v2.8.0 f405454403cb2d0c453c239b50b6d40d4e4f193e" ;;
    vouchryx)       echo "v0.9.0 55a42b639d329646aa62d20b7c0551ee83641ff0" ;;
    idryx)          echo "v1.4.1 5d7b11e02fc3219662613ad056772f9a9e7789b6" ;;
    heraldyx)       echo "v0.10.0 9e896aaa2cb583d0cd406cbd82d23339746757f5" ;;
    scopyx)         echo "v1.3.1 6adfc05aa31ba799ca2894dda9863eb44e6e506f" ;;
    costcrew)       echo "v0.11.0 fc6352fc339e88869a20e1b6aea13a5b8b43e89e" ;;
    typryx)         echo "v0.6.1 fb570e359f995c0b0bd7dae1424a337b633fb7a6" ;;
    trailryx)       echo "v1.7.0 0b9c51415648ec19805978cff46b54ffc35f7b4f" ;;
    qryx)           echo "v1.2.1 bf485c6969ed81cee540106215aad890cb211f43" ;;
    mockryx)        echo "v0.5.1 213b18e5ea2652b6db759938fdcc4016bc9bdbaa" ;;
    agent-stack-go) echo "v2.0.3 7a858dfb7338325848e48629b8625fe995ca0c2a" ;;
    engram)         echo "v3.1.0 28ad83f9a37f54e23797c833b40921033b04c334" ;;
    verdryx)        echo "v0.4.0 0565efd274881bbc5fc7c69c21e381ae5fa73911" ;;
    *)              ;;
  esac
}
# Where a build lands before it is installed, so nothing is ever compiled
# directly onto a path something else may be reading or executing.
BUILD_DIR="$STACK_UP_HOME/build"
LEGACY_BIN_DIR="$STACK_UP_HOME/bin"
POLICY_FILE="$STACK_UP_HOME/wardryx-policy.yaml"
EVENTS_FILE="$EVENTS_DIR/tokenfuse.ndjson"
# The record plane's own data directory. Under the sandbox's home, not
# ~/.taipan: unlike engram.engram or verdryx.db, nothing else in the stack
# looks this path up by convention, so it belongs beside events/ and logs/ as
# this launcher's own state rather than beside the installed binaries.
RECORDS_DIR="$STACK_UP_HOME/records"
# The tenant the record plane seals under. trailryx-node's own default, named here so
# that the seal and the keyryx witness, which reads this tenant's directory, cannot
# disagree (invariant 30).
RECORDS_TENANT="acme"
# The trust domain every demo agent identity in this launcher is minted under
# (see seed_demo and seed_demo_fleet below). Named once here rather than left
# as a literal repeated at each call site: the record plane refuses every
# line whose agent is outside the domain it is given, silently and by name
# (foreign_trust_domain), so a copy of this string that drifted from the real
# one would make it import nothing and say nothing was wrong.
#
# Configurable since 2026-08-27, and written to disk rather than only held in
# a variable: the record plane's seal runs from a timer that inherits no
# environment, so a domain the launcher knows and the timer does not is the
# same silent nothing this comment already warns about, one layer down.
DEMO_TRUST_DOMAIN="${STACK_UP_TRUST_DOMAIN:-demo.local}"

GATEWAY_PORT=4100
CLOUD_PORT=8080
DASH_PORT=3000
WARDRYX_PORT=8090
IDRYX_PORT=8081
# keyryx: custody (wardryx's approval key) and the witness of the record. Both are
# keyryx's own defaults (KEYRYX_ADDR 127.0.0.1:4340, witness 127.0.0.1:4341).
KEYRYX_PORT=4340
KEYRYX_WITNESS_PORT=4341
SCOPYX_PORT=4300
VOUCHRYX_PORT=4310
COSTCREW_PORT=8321
TYPRYX_PORT=4320
# tokenfuse's own default for TOKENFUSE_MCP_ADDR (components.json), reused
# rather than picked here: the broker only ever starts alongside typryx (see
# the --with-typed block below), and this is the address tokenfuse's own
# tooling already expects when nothing overrides it.
BROKER_PORT=4200
# typryx's own default for TYPRYX_PROXY_ADDR (typryx cmd/typryx/wardryxproxy.go),
# reused rather than picked here. The proxy only ever starts under
# --typed-risk-signal, between the MCP broker and wardryx.
TYPRYX_PROXY_PORT=4330
# The two deadlines of the typed risk signal, aligned with stack-single#88.
# The proxy asks its typed backend BEFORE it forwards the decision to wardryx,
# so the ask deadline is spent first and the broker's decide deadline has to
# outlast it. typryx's own default for the ask is 150 ms (typryx v0.4.0 release
# notes), which drops almost every real answer: measured 2026-09-30 on a frozen
# 434-question test, Jev's median is 229 ms and a qwen2.5:7b own-model's 2130 ms
# on 8 vCPU. A late answer is dropped, the call is forwarded with no signal, and
# a hold_if_signal rule then never fires without anything saying so. 3000 clears
# both medians and is inside typryx's accepted range (1 to 5000). The broker's
# decide deadline is TOKENFUSE_MCP_WARDRYX_TIMEOUT_MS, the one tokenfuse reads
# for a decide that carries a tool_call (invariant 74; wardryx.rs); 7000 is the
# ask plus wardryx's own time with room. The LLM gateway's own wardryx timeout
# is not touched: its decisions never go through the proxy.
RISK_ASK_TIMEOUT_MS=3000
RISK_DECIDE_TIMEOUT_MS=7000

# --------------------------------------------------------------------------
# Options
# --------------------------------------------------------------------------

ONLY_MONEY=0
NO_DASHBOARD=0
NO_DEMO=0
DEMO_FLEET=0
NO_TOOLS=0
NO_NOTIFY=0
NO_EGRESS=0
WITH_DELEGATION=0
WITH_FINOPS=0
WITH_TYPED=0
# The typed-answers data mode (see resolve_typed_mode below). Empty means the
# operator did not choose one, which is today's behaviour exactly.
TYPED_MODE=""
TYPED_KEY_FILE=""
TYPED_MODEL_URL=""
TYPED_MODEL=""
TYPED_PLAN=0
TYPED_TRAINING=0
# The typed risk signal (see resolve_typed_mode below): off unless asked for.
TYPED_RISK_SIGNAL=0
# The most any one run may be granted, handed to the gateway as
# TOKENFUSE_MAX_RUN_BUDGET_USD (tokenfuse invariant 73). 5.00 is tokenfuse's own
# DEFAULT_RUN_BUDGET, so with no flag an ordinary run is exactly what it was and
# only a caller-declared larger budget is clamped. ASKED records whether the
# operator typed the flag, because a gateway too old to read the variable is a
# warning for the default and a refusal for a figure somebody chose.
RUN_BUDGET_CEILING_USD="5.00"
RUN_BUDGET_CEILING_ASKED=0
# The agent firewall's mode, handed to every gateway start as TOKENFUSE_FIREWALL
# (tokenfuse's firewall: taint labels from what a run read, capabilities refused
# under them, and the anti-exfiltration floor). enforce by default @claude 2026-10-13:
# a run that has read untrusted input and then asks for exec, write or network
# egress is refused, and a run holding a secret cannot egress. shadow records those
# refusals and lets the calls through; off turns the firewall off. It comes from
# --firewall only, never from the caller's environment, the same rule as the
# run-budget ceiling. resolve_firewall_mode refuses any other word, because tokenfuse
# keeps its shadow default silently for a value it does not name.
FIREWALL_MODE="enforce"
# The PII masks, handed to every gateway start as TOKENFUSE_DLP_PII and to the MCP
# broker start as TOKENFUSE_MCP_DLP_PII. tokenfuse keeps them off when the variable is
# unset, and keeps off for any value it does not name, without a word
# (crates/gateway/src/defaults.rs, dlp_pii_mode_from; the broker's match in
# crates/gateway/src/main.rs). @decided 2026-10-13: shadow here, so personal data in
# prompts and tool arguments is recorded as an event and never refused, and one
# switch, --pii, runs them in mask, block or off instead. It comes from --pii only,
# never from the caller's environment, the same rule as the agent firewall.
# @claude 2026-10-13: "recorded as an event" in the paraphrase above is wrong about the mechanism,
# and the decision (shadow by default, never refused) stands: shadow writes no event and no trace row.
# The gateway adds an x-fuse-dlp header and the broker logs a warning,
# each with the count and kinds found, and marks _tokenfuse.dlp_pii on tool responses.
# resolve_pii_mode refuses any other word, because a misspelling would switch the
# scanner off silently.
PII_MODE="shadow"
FORCE_INSTALL=0
# keyryx is part of every install (invariant 30): custody signs the sealed record's
# root and the witness reads it. --without-keyryx turns it off, from the flag only,
# never from the caller's environment. The record pack is then unsigned.
WITHOUT_KEYRYX=0
# --repin-record-key moves the record seal's pin to custody's active trailryx-root key (invariant
# 31). Without it a kept pin is kept, and a pin custody has rotated past is refused with a reason.
REPIN_RECORD_KEY=0
# --from-main builds sibling or main checkouts instead of the pinned releases (the
# pin table above). A developer switch: it is never the default, and it says so.
FROM_MAIN=0
WORKSPACE="${STACK_UP_WORKSPACE:-$(dirname "$SCRIPT_DIR")}"

# Print the comment header above, from the first descriptive line to the last
# contiguous comment line. Derived rather than a fixed line range, so editing
# the header can never silently truncate --help halfway through the flags.
usage() { awk 'NR<3 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --only)
      shift
      [ "${1:-}" = "money" ] || { echo "stack-up: --only takes 'money'" >&2; exit 2; }
      ONLY_MONEY=1 ;;
    --only=money) ONLY_MONEY=1 ;;
    --no-dashboard) NO_DASHBOARD=1 ;;
    --no-demo) NO_DEMO=1 ;;
    --with)
      shift
      [ "${1:-}" = "demo-fleet" ] || { echo "stack-up: --with takes 'demo-fleet'" >&2; exit 2; }
      DEMO_FLEET=1 ;;
    --with=demo-fleet) DEMO_FLEET=1 ;;
    --no-tools) NO_TOOLS=1 ;;
    --no-notify) NO_NOTIFY=1 ;;
    --no-egress) NO_EGRESS=1 ;;
    --with-delegation) WITH_DELEGATION=1 ;;
    --with-finops) WITH_FINOPS=1 ;;
    --with-typed) WITH_TYPED=1 ;;
    --typed-mode) shift; TYPED_MODE="${1:-}"; [ -n "$TYPED_MODE" ] || { echo "stack-up: --typed-mode needs jev, own-model or off" >&2; exit 2; } ;;
    --typed-mode=*) TYPED_MODE="${1#--typed-mode=}"; [ -n "$TYPED_MODE" ] || { echo "stack-up: --typed-mode needs jev, own-model or off" >&2; exit 2; } ;;
    --typed-key-file) shift; TYPED_KEY_FILE="${1:-}"; [ -n "$TYPED_KEY_FILE" ] || { echo "stack-up: --typed-key-file needs a file path" >&2; exit 2; } ;;
    --typed-key-file=*) TYPED_KEY_FILE="${1#--typed-key-file=}"; [ -n "$TYPED_KEY_FILE" ] || { echo "stack-up: --typed-key-file needs a file path" >&2; exit 2; } ;;
    --typed-model-url) shift; TYPED_MODEL_URL="${1:-}"; [ -n "$TYPED_MODEL_URL" ] || { echo "stack-up: --typed-model-url needs a URL ending in /v1" >&2; exit 2; } ;;
    --typed-model-url=*) TYPED_MODEL_URL="${1#--typed-model-url=}"; [ -n "$TYPED_MODEL_URL" ] || { echo "stack-up: --typed-model-url needs a URL ending in /v1" >&2; exit 2; } ;;
    --typed-model) shift; TYPED_MODEL="${1:-}"; [ -n "$TYPED_MODEL" ] || { echo "stack-up: --typed-model needs a model name" >&2; exit 2; } ;;
    --typed-model=*) TYPED_MODEL="${1#--typed-model=}"; [ -n "$TYPED_MODEL" ] || { echo "stack-up: --typed-model needs a model name" >&2; exit 2; } ;;
    --typed-training) TYPED_TRAINING=1 ;;
    --typed-risk-signal) TYPED_RISK_SIGNAL=1 ;;
    --run-budget-ceiling) shift; RUN_BUDGET_CEILING_USD="${1:-}"; RUN_BUDGET_CEILING_ASKED=1 ;;
    --run-budget-ceiling=*) RUN_BUDGET_CEILING_USD="${1#--run-budget-ceiling=}"; RUN_BUDGET_CEILING_ASKED=1 ;;
    --firewall) shift; FIREWALL_MODE="${1:-}" ;;
    --firewall=*) FIREWALL_MODE="${1#--firewall=}" ;;
    --pii) shift; PII_MODE="${1:-}" ;;
    --pii=*) PII_MODE="${1#--pii=}" ;;
    --typed-plan|--plan) TYPED_PLAN=1 ;;
    --force-install) FORCE_INSTALL=1 ;;
    --from-main) FROM_MAIN=1 ;;
    --without-keyryx) WITHOUT_KEYRYX=1 ;;
    --repin-record-key) REPIN_RECORD_KEY=1 ;;
    --workspace) shift; WORKSPACE="${1:-}"; [ -n "$WORKSPACE" ] || { echo "stack-up: --workspace needs a directory" >&2; exit 2; } ;;
    -h|--help) usage; exit 0 ;;
    *) echo "stack-up: unknown option '$1' (try --help)" >&2; exit 2 ;;
  esac
  shift
done

if [ "$FROM_MAIN" -eq 1 ]; then
  printf 'stack-up: --from-main builds sibling or main checkouts, NOT the pinned release tags (invariant 29). A developer switch: nothing it builds is a release.\n' >&2
fi
if [ "$REPIN_RECORD_KEY" -eq 1 ] && [ "$WITHOUT_KEYRYX" -eq 1 ]; then
  echo "stack-up: --repin-record-key needs keyryx, and --without-keyryx turns keyryx off" >&2
  exit 2
fi

# --------------------------------------------------------------------------
# Typed answers: where the data goes
#
# Resolved HERE, straight after the arguments and before anything is built,
# probed or written, so a bad choice is refused in milliseconds and never after
# a twenty-minute build. `--typed-plan` stops right after this block.
#
# @decided 2026-09-30: a customer picks one of three data modes for typed
# answers. jev sends the named fields of each question to TypeSafe AI's hosted
# API. own-model points typryx at the customer's own OpenAI-compatible server,
# so nothing leaves their hardware. off starts nothing. The choice is explicit:
# no mode is picked for anyone, and `--with-typed` alone keeps the stub backend.
#
# THE KEY IS A FILE, NEVER A VALUE. This launcher checks the file exists and is
# not blank (`grep -q`, which prints nothing) and hands typryx the PATH in its
# environment; typryx reads the bytes itself. The content is never put in a
# variable here, an argument, or a log line. Held by scripts/typed-mode.sh.
#
# AN EXPORTED VARIABLE CANNOT REDIRECT A CHOSEN MODE. Under jev or own-model the
# other backend's variables are removed from typryx's environment (`env -u`),
# so a stale TYPRYX_JEV_URL left in a shell cannot send the key somewhere the
# operator did not name.
#
# TYPRYX_ENV is the exact argument list the launch hands to `env`, and the plan
# prints that same array, so the plan cannot drift from the launch.
#
# THE LOCAL TRAINING LOG is a separate, second opt-in: `--typed-training`.
# @decided 2026-09-30: a customer can train a model of their own on their own
# questions and their own human judgements, typryx keeps the records for it,
# and the log is off unless switched on. It sets typryx's TYPRYX_TRAINING_DIR to
# a private directory beside the ledger (the export needs the ledger too, for
# the human truths, and the launch already gives typryx one). The log holds the
# question fields a template lets through and never a backend's answer, so a
# hosted provider's answers cannot become labels through it. Nothing here
# reads it or sends it anywhere; the README shows `typryx export --training`.
# --------------------------------------------------------------------------

TYPED_BACKEND=""
TYPED_LEAVES=""
TYPED_RISK_LEAVES=""
TYPRYX_ENV=()
TYPRYX_PROXY_ENV=()
# typryx's own state directory under this launcher's, and the two places in it
# the launch and the plan must agree on.
TYPED_STATE_DIR="$STACK_UP_HOME/typryx"
TYPED_LEDGER_DIR="$TYPED_STATE_DIR/ledger"
TYPED_TRAINING_DIR="$TYPED_STATE_DIR/training"

typed_refuse() { printf 'stack-up: %s\n' "$*" >&2; exit 2; }

# typed_key_file_ok <flag> - refuse unless $TYPED_KEY_FILE is a readable file
# with something in it. Makes the path absolute first: it is handed to another
# process that may not share this one's working directory.
typed_key_file_ok() {
  case "$TYPED_KEY_FILE" in /*) ;; *) TYPED_KEY_FILE="$PWD/$TYPED_KEY_FILE" ;; esac
  [ -e "$TYPED_KEY_FILE" ] || typed_refuse "$1: $TYPED_KEY_FILE does not exist"
  { [ -f "$TYPED_KEY_FILE" ] && [ -r "$TYPED_KEY_FILE" ]; } || typed_refuse "$1: $TYPED_KEY_FILE is not a readable file"
  grep -q '[^[:space:]]' "$TYPED_KEY_FILE" 2>/dev/null || typed_refuse "$1: $TYPED_KEY_FILE is empty (the file must hold the key)"
}

# typed_make_training_dir <dir> - create the training directory private (0700),
# and tighten it if it already existed looser. typryx creates it 0700 itself
# when it is missing; this makes it true for the launcher's own part too and
# for a directory somebody made earlier with the default umask.
typed_make_training_dir() {
  ( umask 077; mkdir -p "$1" ) && chmod 700 "$1"
}

# typed_bin_has_training <typryx-binary> - does this typryx have a training log?
# Judged by its own `export` usage naming -training-dir, so an older typryx (the
# log arrived in v0.3.0) is refused instead of silently ignoring a variable it
# has never heard of while the operator believes the log is on.
typed_bin_has_training() {
  local help
  [ -x "$1" ] || return 1
  help="$("$1" export -h 2>&1)"
  case "$help" in *-training-dir*) return 0 ;; *) return 1 ;; esac
}

resolve_typed_mode() {
  case "$TYPED_MODE" in
    ""|jev|own-model|off) ;;
    *) typed_refuse "--typed-mode takes jev, own-model or off (got '$TYPED_MODE')" ;;
  esac
  if [ -n "$TYPED_KEY_FILE" ] && [ "$TYPED_MODE" != jev ] && [ "$TYPED_MODE" != own-model ]; then
    typed_refuse "--typed-key-file needs --typed-mode jev or own-model"
  fi
  if [ "$TYPED_TRAINING" -eq 1 ] && [ "$TYPED_MODE" = off ]; then
    typed_refuse "--typed-training and --typed-mode off contradict each other: off starts no typryx, so there is nothing to keep a log"
  fi
  if { [ -n "$TYPED_MODEL_URL" ] || [ -n "$TYPED_MODEL" ]; } && [ "$TYPED_MODE" != own-model ]; then
    typed_refuse "--typed-model-url and --typed-model belong to --typed-mode own-model"
  fi

  case "$TYPED_MODE" in
    off)
      [ "$WITH_TYPED" -eq 0 ] || typed_refuse "--typed-mode off and --with-typed contradict each other: pick one"
      ;;
    jev)
      [ -n "$TYPED_KEY_FILE" ] || typed_refuse "--typed-mode jev needs --typed-key-file <path>: a file holding the Jev key, never the key itself"
      typed_key_file_ok --typed-key-file
      WITH_TYPED=1
      TYPED_BACKEND=jev
      TYPED_LEAVES="the named fields of each question go to TypeSafe AI's hosted Jev API (typryx's template allowlist decides which fields); nothing else"
      TYPRYX_ENV=(-u TYPRYX_JEV_URL -u TYPRYX_JEV_MODEL
        -u TYPRYX_OPENAI_URL -u TYPRYX_OPENAI_MODEL -u TYPRYX_OPENAI_KEY_FILE
        "TYPRYX_BACKEND=jev" "TYPRYX_JEV_KEY_FILE=$TYPED_KEY_FILE")
      ;;
    own-model)
      [ -n "$TYPED_MODEL_URL" ] || typed_refuse "--typed-mode own-model needs --typed-model-url <url>: your model server's base URL, ending in /v1"
      [ -n "$TYPED_MODEL" ] || typed_refuse "--typed-mode own-model needs --typed-model <name>: the model name your server knows"
      # http(s), a host, optional port and path, ending in /v1 or /v1/; no
      # userinfo (a credential in a URL lands in logs), no query, no fragment.
      [[ "$TYPED_MODEL_URL" =~ ^https?://[^/?#@[:space:]]+(/[^?#[:space:]]*)?/v1/?$ ]] \
        || typed_refuse "--typed-model-url '$TYPED_MODEL_URL' must be an http(s) URL ending in /v1, with no userinfo, query or fragment"
      case "$TYPED_MODEL" in
        *[[:space:][:cntrl:]]*) typed_refuse "--typed-model must be a single token without spaces" ;;
      esac
      WITH_TYPED=1
      TYPED_BACKEND=openai-logprobs
      TYPED_LEAVES="questions go only to the model server you named, $TYPED_MODEL_URL; nothing goes to TypeSafe or anyone else"
      # Every `-u` comes BEFORE the first NAME=VALUE: `env` stops reading its
      # own options at the first assignment and runs whatever follows as the
      # command, so a later `-u` would be executed as a program ("env: -u: No
      # such file or directory", found running typryx through this array).
      if [ -n "$TYPED_KEY_FILE" ]; then
        typed_key_file_ok --typed-key-file
        TYPRYX_ENV=(-u TYPRYX_JEV_KEY_FILE -u TYPRYX_JEV_URL -u TYPRYX_JEV_MODEL
          "TYPRYX_BACKEND=openai-logprobs" "TYPRYX_OPENAI_URL=$TYPED_MODEL_URL" "TYPRYX_OPENAI_MODEL=$TYPED_MODEL"
          "TYPRYX_OPENAI_KEY_FILE=$TYPED_KEY_FILE")
      else
        TYPRYX_ENV=(-u TYPRYX_JEV_KEY_FILE -u TYPRYX_JEV_URL -u TYPRYX_JEV_MODEL -u TYPRYX_OPENAI_KEY_FILE
          "TYPRYX_BACKEND=openai-logprobs" "TYPRYX_OPENAI_URL=$TYPED_MODEL_URL" "TYPRYX_OPENAI_MODEL=$TYPED_MODEL")
      fi
      ;;
    "")
      # Not chosen: today's behaviour, byte for byte. typryx only with
      # --with-typed, and then whatever backend the operator exported, else stub.
      TYPED_BACKEND="${TYPRYX_BACKEND:-stub}"
      TYPRYX_ENV=("TYPRYX_BACKEND=$TYPED_BACKEND")
      if [ "$TYPED_BACKEND" = stub ]; then
        TYPED_LEAVES="nothing: the stub backend is deterministic and makes no outbound call"
      else
        TYPED_LEAVES="whatever the TYPRYX_BACKEND you exported does; this launcher did not choose it"
      fi
      ;;
  esac

  # The training log, last: it is one more NAME=VALUE at the END of the array,
  # after every `-u`, so the ordering rule above still holds. Off (the default)
  # adds nothing to the array and nothing to the plan.
  if [ "$TYPED_TRAINING" -eq 1 ]; then
    [ "$WITH_TYPED" -eq 1 ] || typed_refuse "--typed-training needs typryx to run: add --with-typed, or choose --typed-mode jev or own-model"
    TYPRYX_ENV+=("TYPRYX_TRAINING_DIR=$TYPED_TRAINING_DIR")
  fi

  # The typed risk signal: typryx's answer to "how risky is this tool call"
  # put in front of wardryx. It needs a typryx to ask and a wardryx to ask it
  # for, and it is refused here, at argument parsing, when either is off.
  if [ "$TYPED_RISK_SIGNAL" -eq 1 ]; then
    [ "$TYPED_MODE" != off ] || typed_refuse "--typed-risk-signal and --typed-mode off contradict each other: off starts no typryx, so there is nothing to give wardryx a signal"
    [ "$WITH_TYPED" -eq 1 ] || typed_refuse "--typed-risk-signal needs typryx to run: add --with-typed, or choose --typed-mode jev or own-model"
    [ "$ONLY_MONEY" -eq 0 ] || typed_refuse "--typed-risk-signal needs wardryx, and --only money does not start it"
    # Which data leaves with it. The proxy asks the SAME backend the service
    # uses, about every brokered call's tool name, arguments and target, so
    # a mode that sends fields to a hosted API sends these too, and the plan
    # must say so before anything starts.
    case "$TYPED_BACKEND" in
      stub)            TYPED_RISK_LEAVES="nothing: the stub backend makes no outbound call (and its probabilities carry no information, so a hold_if_signal rule over them holds on nothing real)" ;;
      jev)             TYPED_RISK_LEAVES="the tool name, the arguments and the target of EVERY brokered tool call go to TypeSafe AI's hosted Jev API, one ask per call (typryx's template allowlist: tool, arguments, target, nothing else)" ;;
      openai-logprobs) TYPED_RISK_LEAVES="the tool name, the arguments and the target of every brokered tool call go to the model server you named, $TYPED_MODEL_URL, one ask per call; nothing goes to TypeSafe or anyone else" ;;
      *)               TYPED_RISK_LEAVES="whatever the TYPRYX_BACKEND you exported does with the tool name, arguments and target of every brokered tool call; this launcher did not choose it" ;;
    esac
    # The proxy's own environment: the same backend settings the service gets
    # (TYPRYX_ENV, so a chosen mode reaches it and a stale exported variable
    # cannot redirect it), minus everything that would make it a second
    # writer of the service's files. No journal and no ledger: the journal is
    # one hash-chained file on the bus with one writer, and a second process
    # appending to it breaks the chain agent-conform now verifies; a
    # differently named journal would be a stream no reader accepts as typryx's.
    # No training log either: it would copy every tool call's arguments into
    # it. No keys: the broker cannot add an X-Typryx-Key header, and a
    # loopback bind needs none (typryx refuses a wide bind without them).
    # Every `-u` first, then the assignments, the same ordering rule as above.
    TYPRYX_PROXY_ENV=(-u TYPRYX_EVENTS -u TYPRYX_LEDGER_DIR -u TYPRYX_KEYS -u TYPRYX_TRAINING_DIR
      -u TYPRYX_ALLOW_OPEN_BIND)
    local e
    for e in ${TYPRYX_ENV[@]+"${TYPRYX_ENV[@]}"}; do
      case "$e" in TYPRYX_TRAINING_DIR=*) continue ;; esac
      TYPRYX_PROXY_ENV+=("$e")
    done
    TYPRYX_PROXY_ENV+=("TYPRYX_PROXY_TEMPLATE=action.risk_class" "TYPRYX_PROXY_ASK_TIMEOUT_MS=$RISK_ASK_TIMEOUT_MS")
  fi
}

print_typed_plan() {
  if [ "$WITH_TYPED" -eq 0 ]; then
    printf 'typed: typryx is not started (mode: %s); nothing typed-related would run or leave this machine\n' "${TYPED_MODE:-off, the default}"
    return 0
  fi
  printf 'typed: mode: %s\n' "${TYPED_MODE:-default (--with-typed alone)}"
  printf 'typed: backend: %s\n' "$TYPED_BACKEND"
  printf 'typed: leaves this machine: %s\n' "$TYPED_LEAVES"
  if [ -n "$TYPED_KEY_FILE" ]; then
    printf 'typed: key file: %s (this launcher only checked it is not blank; it never reads or prints the key)\n' "$TYPED_KEY_FILE"
  fi
  if [ "$TYPED_TRAINING" -eq 1 ]; then
    printf 'typed: training log: on (opt-in; typryx writes one line per answered, templated question)\n'
    printf 'typed: training dir: %s (created 0700, local disk only; holds the question fields a template lets through, no backend answer)\n' "$TYPED_TRAINING_DIR"
    printf 'typed: ledger dir: %s (the human truths the export pairs them with)\n' "$TYPED_LEDGER_DIR"
    printf 'typed: export: typryx export --training --training-dir %s --ledger %s\n' "$TYPED_TRAINING_DIR" "$TYPED_LEDGER_DIR"
  fi
  local e unset_next=0
  for e in "${TYPRYX_ENV[@]}"; do
    if [ "$unset_next" -eq 1 ]; then
      printf 'typed: env: -u %s\n' "$e"; unset_next=0
    elif [ "$e" = "-u" ]; then
      unset_next=1
    else
      printf 'typed: env: %s\n' "$e"
    fi
  done
  if [ "$TYPED_RISK_SIGNAL" -eq 1 ]; then
    printf 'typed: risk signal: on (opt-in): typryx wardryx-proxy on 127.0.0.1:%s in front of wardryx; only the MCP broker is pointed at it, the LLM gateway keeps talking to wardryx directly\n' "$TYPRYX_PROXY_PORT"
    printf 'typed: risk signal leaves this machine: %s\n' "$TYPED_RISK_LEAVES"
    printf 'typed: risk signal cost: one ask of that backend per eligible brokered call, capped by the proxy'"'"'s own TYPRYX_MAX_CALLS_PER_HOUR (typryx default 1000, separate from the service'"'"'s)\n'
    printf 'typed: risk signal policy: stack-up-typed-risk-hold holds a brokered call whose risk class is destructive, external_send or financial at 0.8 or more, and holds one the signal never reaches (when_absent: hold; invariant 28); an approval lifts one call\n'
    printf 'typed: tool hold: on with this flag: a brokered tool call nothing grants waits for a person (tool-hold, when_no_grant: hold; invariant 34); grant-drills and grant-broker-demo are seeded beside it, and model calls pass\n'
    printf 'typed: risk signal deadlines: the proxy waits %s ms for the backend'"'"'s answer (typryx'"'"'s own default, 150 ms, would drop a hosted or local-model answer), the broker waits %s ms for the decision\n' "$RISK_ASK_TIMEOUT_MS" "$RISK_DECIDE_TIMEOUT_MS"
    unset_next=0
    for e in "${TYPRYX_PROXY_ENV[@]}"; do
      if [ "$unset_next" -eq 1 ]; then
        printf 'typed: proxy env: -u %s\n' "$e"; unset_next=0
      elif [ "$e" = "-u" ]; then
        unset_next=1
      else
        printf 'typed: proxy env: %s\n' "$e"
      fi
    done
  elif [ "$WITH_TYPED" -eq 1 ]; then
    printf 'typed: risk signal: off (the broker reaches no policy plane, so no tool call meets a policy decision point; --typed-risk-signal turns it on)\n'
  fi
}

# resolve_run_budget_ceiling - refuse a ceiling the gateway would refuse, here,
# before anything is built. tokenfuse reads TOKENFUSE_MAX_RUN_BUDGET_USD as exact
# microdollars and exits 2 at start on anything but a positive decimal with at
# most six places (measured 2026-10-04 against a v1.5.0 gateway: `0`, `0.00`,
# `.5`, `5.`, `+5`, `1e9`, `abc` and 9223372036854.775808 all exit 2; `5`,
# `005`, `0.000001`, 9223372036854.775807 start). Twelve integer digits stay
# inside that range, and a gateway that dies at "did not come up" after a
# multi-minute build is the failure this check exists to move to millisecond 0.
resolve_run_budget_ceiling() {
  if [[ "$RUN_BUDGET_CEILING_USD" =~ ^[0-9]{1,12}(\.[0-9]{1,6})?$ ]] && [[ "$RUN_BUDGET_CEILING_USD" =~ [1-9] ]]; then
    return 0
  fi
  echo "stack-up: --run-budget-ceiling takes a positive number of US dollars with at most six decimals, for example 5.00 (got '$RUN_BUDGET_CEILING_USD')" >&2
  exit 2
}

# resolve_firewall_mode - the agent firewall's switch, refused here, before anything
# is built, unless it is one of the three words tokenfuse reads. tokenfuse's own
# from_env() reads TOKENFUSE_FIREWALL for enforce, shadow and off and keeps its
# default (shadow) for any other value with no warning (crates/gateway/src/
# firewall.rs at tokenfuse main b3373bf), so a misspelling here would run the box in
# shadow while the operator believes it enforces. Case-sensitive, as tokenfuse is:
# "Enforce" would be the same silent fallback.
resolve_firewall_mode() {
  case "$FIREWALL_MODE" in
    enforce|shadow|off) return 0 ;;
  esac
  echo "stack-up: --firewall takes enforce, shadow or off (got '$FIREWALL_MODE')" >&2
  exit 2
}

# resolve_pii_mode - the PII masks' switch, refused here, before anything is built,
# unless it is one of the four words tokenfuse reads. tokenfuse keeps the off default
# for any other value without a word (defaults.rs, dlp_pii_mode_from; the broker's
# match in main.rs), so a misspelling would switch the scanner off while the operator
# believes it records. Case-sensitive, as tokenfuse is.
resolve_pii_mode() {
  case "$PII_MODE" in
    off|shadow|mask|block) return 0 ;;
  esac
  echo "stack-up: --pii takes off, shadow, mask or block (got '$PII_MODE')" >&2
  exit 2
}

print_launch_plan() {
  if [ "$WITHOUT_KEYRYX" -eq 1 ]; then
    printf 'launch: record signing: off (--without-keyryx): the record pack is UNSIGNED and nothing witnesses it; this is the weaker setting\n'
  else
    printf 'launch: record signing: keyryx (on by default: custody signs each sealed root under trailryx-root, and the witness reads the record; --without-keyryx turns it off)\n'
  fi
  if [ "$FROM_MAIN" -eq 1 ]; then
    printf 'launch: components: built from SIBLING OR MAIN CHECKOUTS (--from-main), NOT the pinned release tags (invariant 29)\n'
  else
    printf 'launch: components: built from their pinned release tags, each at the commit the pin table names (invariant 29); a checkout that is not that commit is refused; engram and verdryx, the two Python tools, are installed the same way\n'
  fi
  printf 'launch: gateway run-budget ceiling: %s USD per run (TOKENFUSE_MAX_RUN_BUDGET_USD; a budget that comes from the caller, a policy default or the built-in default is clamped to it, a Cloud budget is not)\n' "$RUN_BUDGET_CEILING_USD"
  printf 'launch: agent firewall: %s (TOKENFUSE_FIREWALL on every gateway start; enforce refuses exec, write and network egress on a run that read untrusted input, and network egress on a run holding a secret; shadow records those refusals and lets them through; off turns the firewall off)\n' "$FIREWALL_MODE"
  printf 'launch: PII masks: %s (TOKENFUSE_DLP_PII on every gateway start and TOKENFUSE_MCP_DLP_PII on the MCP broker; off records nothing, shadow notes how many and which kinds (a gateway response header, a broker log line; no event or trace row) and forwards the data unchanged, mask redacts it before it is forwarded, block refuses the call that carries it)\n' "$PII_MODE"
}

# resolve_cloud_key - an operator's own STACK_UP_CLOUD_KEY, refused here, before
# anything is built, unless it is 16 to 128 characters from A-Z a-z 0-9 . _ ~ -.
# The key is written into TOKENFUSE_CLOUD_KEYS as "<key>:default:admin", where a
# ':' or ',' would split it into a different spec (tokenfuse's parse_keys skips a
# malformed entry, and a cloud with no valid entry authenticates nobody), and
# into the dashboard link's query string, where '&', '#' or a space would cut it.
# Sixteen is a floor against setting it back to a short word such as the old
# public `devkey`. The value is never printed here, only what is wrong with it.
# Unset, up.sh mints one per run (CLOUD_KEY, above the first gateway start).
resolve_cloud_key() {
  [ -n "${STACK_UP_CLOUD_KEY:-}" ] || return 0
  if [[ "$STACK_UP_CLOUD_KEY" =~ ^[A-Za-z0-9._~-]{16,128}$ ]]; then
    return 0
  fi
  echo "stack-up: STACK_UP_CLOUD_KEY must be 16 to 128 characters from A-Z a-z 0-9 . _ ~ - (it goes into TOKENFUSE_CLOUD_KEYS and the dashboard link); unset it to have one minted for this run" >&2
  exit 2
}

resolve_pii_mode
resolve_firewall_mode
resolve_cloud_key
resolve_run_budget_ceiling
resolve_typed_mode
if [ "$TYPED_PLAN" -eq 1 ]; then
  print_launch_plan
  print_typed_plan
  exit 0
fi

# --------------------------------------------------------------------------
# Small helpers
# --------------------------------------------------------------------------

log()  { printf '\033[1;36m[stack-up]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[stack-up]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[stack-up] error:\033[0m %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# port_busy <port> -> 0 (true) if something is already listening
port_busy() {
  if have lsof; then
    lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
  elif have nc; then
    nc -z 127.0.0.1 "$1" >/dev/null 2>&1
  else
    curl -fsS -o /dev/null "http://127.0.0.1:$1/" 2>/dev/null
  fi
}

# stale_paths <marker> <path...> -> 0 (true=rebuild) if marker missing or any
# path is newer than it. Roots are given explicitly so we never walk target/
# or node_modules.
stale_paths() {
  local marker="$1"; shift
  [ -f "$marker" ] || return 0
  local hit
  hit="$(find "$@" -newer "$marker" 2>/dev/null | head -1)"
  [ -n "$hit" ]
}

# ---- installing into the shared home -------------------------------------
#
# `$BIN_DIR` is the published home (see the layout block), which means we are
# not its only writer: `taipan up` installs the same binaries there. So we
# decide by PROVENANCE, never by mtime - a rebuild of old sources is newer than
# a fresh release, and a `cp` mtime says nothing about which build won. Every
# file we install has its checksum recorded; on a later run a file whose
# checksum still matches that record is ours to refresh, and one that does not
# belongs to somebody else and is left exactly where it is.
#
# Leaving it is the right default rather than a cop-out: the deploy CLI
# outranks the quickstart, the binary is discoverable either way (which is the
# whole point), and a workspace checkout that happens to be behind cannot
# silently downgrade a deployed one.

# file_sha <path> -> sha256 hex, empty if it cannot be read
file_sha() {
  if have shasum; then shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
  elif have sha256sum; then sha256sum "$1" 2>/dev/null | awk '{print $1}'
  fi
}

# installed_by_us <name> -> 0 (true) if $BIN_DIR/<name> is exactly the file we
# installed, i.e. it is there AND its checksum still matches what we recorded.
#
# Both halves matter. "The file exists and my build stamp is fresh" is not
# enough to conclude there is nothing to do: the file sitting there may have
# been replaced since, in which case the fresh stamp is describing a build that
# is no longer installed. Checking the bytes is what makes a replaced, edited
# or corrupted binary get repaired instead of trusted forever.
installed_by_us() {
  local target="$BIN_DIR/$1" recorded
  [ -f "$target" ] || return 1
  recorded="$(cat "$MARKERS_DIR/$1.sha" 2>/dev/null || true)"
  [ -n "$recorded" ] && [ "$(file_sha "$target")" = "$recorded" ]
}

# foreign_binary <name> -> 0 (true) if something is at $BIN_DIR/<name> that we
# did not put there. --force-install makes this always false, so the caller
# falls through and treats it as an install to (re)do.
foreign_binary() {
  [ "$FORCE_INSTALL" -eq 0 ] || return 1
  [ -e "$BIN_DIR/$1" ] || return 1
  ! installed_by_us "$1"
}

# install_binary <name> <built-file> -> 0 installed, 1 could not install.
# Always via a temp file in the same directory plus a rename, never a cp over
# the live path: the memory plane's `engram-mcp` may be running right now as
# somebody's child process, and overwriting a running executable in place kills
# it on the next page-in. A rename leaves the running process its old inode.
install_binary() {
  local name="$1" src="$2"
  local target="$BIN_DIR/$name" tmp="$BIN_DIR/.tmp.$name.$$"
  if ! cp "$src" "$tmp" 2>/dev/null; then
    warn "$name: could not stage into $BIN_DIR"; rm -f "$tmp"; return 1
  fi
  chmod +x "$tmp" 2>/dev/null
  if ! mv -f "$tmp" "$target" 2>/dev/null; then
    warn "$name: could not install into $BIN_DIR"; rm -f "$tmp"; return 1
  fi
  file_sha "$target" > "$MARKERS_DIR/$name.sha"
  return 0
}

# migrate_legacy <name> - earlier versions of this script built into
# ~/.stack-up/bin. Move a binary left there rather than rebuilding it, so
# upgrading costs nothing and no second copy is left behind to be run by
# accident.
migrate_legacy() {
  local name="$1"
  [ -f "$LEGACY_BIN_DIR/$name" ] || return 0
  [ ! -e "$BIN_DIR/$name" ] || { rm -f "$LEGACY_BIN_DIR/$name"; return 0; }
  log "$name: moving the build from $LEGACY_BIN_DIR into $BIN_DIR"
  if mv "$LEGACY_BIN_DIR/$name" "$BIN_DIR/$name" 2>/dev/null; then
    file_sha "$BIN_DIR/$name" > "$MARKERS_DIR/$name.sha"
    [ -f "$LEGACY_BIN_DIR/.marker-$name" ] \
      && mv "$LEGACY_BIN_DIR/.marker-$name" "$MARKERS_DIR/.marker-$name" 2>/dev/null
  fi
  return 0
}

# rand_hex <bytes> -> hex string of 2*bytes chars
rand_hex() {
  if have openssl; then
    openssl rand -hex "$1" 2>/dev/null && return 0
  fi
  # Fallback: /dev/urandom. Own subshell so the SIGPIPE from head does not
  # trip the caller's pipefail.
  ( set +o pipefail; LC_ALL=C tr -dc 'a-f0-9' < /dev/urandom | head -c $(( $1 * 2 )) )
}

# locate_repo <canonical-lowercase-name> [alt-casing...] -> prints repo path.
# Reuses a sibling checkout under $WORKSPACE if present (never modifies it,
# only reads and runs its own build tool); otherwise shallow-clones it.
locate_repo() {
  local name="$1"; shift
  local cand alt
  cand="$WORKSPACE/$name"
  if [ -d "$cand" ]; then echo "$cand"; return 0; fi
  for alt in "$@"; do
    cand="$WORKSPACE/$alt"
    if [ -d "$cand" ]; then echo "$cand"; return 0; fi
  done
  cand="$REPOS_DIR/$name"
  if [ ! -d "$cand/.git" ]; then
    log "cloning $name from $GH/$name ..." >&2
    git clone --depth 1 "$GH/$name.git" "$cand" >&2 || return 1
  fi
  echo "$cand"
}

# pinned_repo <component> [alt-casing...] -> prints the path of a checkout of
# <component> at its pinned release (invariant 29, the pin table above). The clone
# is ours, under $REPOS_DIR, shallow, at the tag, and it is made again when its HEAD
# is not the pinned commit. A clone that is still not that commit is refused, and
# nothing is built from it. Only --from-main goes to a sibling or main checkout
# instead, through locate_repo, and the warning at the top of the run says so.
pinned_repo() {
  local name="$1" pin tag commit dir
  shift
  if [ "$FROM_MAIN" -eq 1 ]; then
    locate_repo "$name" "$@"
    return
  fi
  pin="$(pin_of "$name")"
  if [ -z "$pin" ]; then
    warn "$name has no line in the pin table, so this launcher cannot pin it. It is built only with --from-main."
    return 1
  fi
  read -r tag commit <<<"$pin"
  dir="$REPOS_DIR/$name"
  if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" != "$commit" ]; then
    rm -rf "$dir"
    log "cloning $name $tag ..." >&2
    git clone --quiet --depth 1 --branch "$tag" "$GH/$name.git" "$dir" 2>/dev/null \
      || { warn "could not clone $name $tag from $GH/$name.git"; return 1; }
  fi
  [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ] || { warn "$name at $dir is not $tag ($commit); refusing to build it."; return 1; }
  echo "$dir"
}

# --------------------------------------------------------------------------
# Process tracking + clean teardown
# --------------------------------------------------------------------------
# Each service is a single process. We record its PID (and the signal it wants
# for a graceful stop) and only ever signal those recorded PIDs, never a PID
# discovered by scanning ps/lsof.

STARTED=()   # entries: "name:pid:SIGNAL"

register() {  # register <name> <pid> <signal>
  STARTED+=("$1:$2:$3")
  echo "$2 $3" > "$PIDS_DIR/$1.pid"
}

# cleanup [status] - stop everything this run started, then leave with a status.
#
# THE STATUS IS NOT ALWAYS 0, and it used to be. `die` runs `exit 1`, the EXIT
# trap below runs this, and a hard-coded `exit 0` here replaced the 1: from the
# moment the trap was armed, every refusal ("gateway did not come up", "needs a
# gateway built from tokenfuse v1.5.0", ...) printed its error and exited 0, so
# anything driving this launcher read a failed bring-up as a success (measured
# 2026-10-04). Called by the EXIT trap with no argument, it leaves with the
# status the script was already exiting with ($? at its first line); called by
# the INT and TERM traps it is told 0, because that is the operator stopping the
# stack on purpose; called by the hold loop it is told 1, because a plane died.
# scripts/die-keeps-its-exit-status.sh runs this function and the trap lines.
cleanup() {
  local rc="${1:-$?}"
  trap - INT TERM EXIT
  [ "${#STARTED[@]}" -eq 0 ] && exit "$rc"
  echo
  log "stopping ..."
  local i entry name pid sig
  for (( i=${#STARTED[@]}-1 ; i>=0 ; i-- )); do
    entry="${STARTED[$i]}"
    name="${entry%%:*}"; pid="${entry#*:}"; sig="${pid##*:}"; pid="${pid%%:*}"
    if kill -0 "$pid" 2>/dev/null; then
      kill "-$sig" "$pid" 2>/dev/null
    fi
  done
  # Give them a moment, then escalate anything still alive to SIGKILL.
  local waited=0
  while [ "$waited" -lt 10 ]; do
    local alive=0
    for entry in "${STARTED[@]}"; do
      pid="${entry#*:}"; pid="${pid%%:*}"
      kill -0 "$pid" 2>/dev/null && alive=1
    done
    [ "$alive" -eq 0 ] && break
    sleep 1; waited=$((waited+1))
  done
  for entry in "${STARTED[@]}"; do
    name="${entry%%:*}"; pid="${entry#*:}"; pid="${pid%%:*}"
    if kill -0 "$pid" 2>/dev/null; then
      warn "$name (pid $pid) ignored the stop signal; sending SIGKILL"
      kill -KILL "$pid" 2>/dev/null
    fi
    rm -f "$PIDS_DIR/$name.pid"
  done
  log "stopped."
  exit "$rc"
}

# wait_health <name> <port> <pid> [path] [timeout]
wait_health() {
  local name="$1" port="$2" pid="$3" path="${4:-/healthz}" timeout="${5:-90}"
  local i=0
  while [ "$i" -lt "$timeout" ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      warn "$name exited before becoming healthy; see $LOGS_DIR/$name.log"
      return 1
    fi
    if curl -fsS -o /dev/null "http://127.0.0.1:$port$path" 2>/dev/null; then
      return 0
    fi
    sleep 1; i=$((i+1))
  done
  warn "$name did not answer $path on :$port within ${timeout}s; see $LOGS_DIR/$name.log"
  return 1
}

# seed_demo: POST a short, clearly-labeled demo dataset to cloud's /v1/ingest
# (admin or ingest role; this run's CLOUD_KEY is admin) so the dashboard has
# something live to show on first open. Cloud
# runs in-memory here (no TOKENFUSE_CLOUD_DATA), so this is fresh every run and
# nothing is written to disk. Two synthetic runs under agent://demo.local/*.
seed_demo() {
  local now recs i off dec
  now=$(( $(date +%s) * 1000 ))
  recs=""
  for i in 1 2 3 4 5 6; do
    off=$(( (7 - i) * 60000 ))
    recs="$recs{\"ts_millis\":$(( now - off )),\"run_id\":\"demo-support-bot\",\"model\":\"gpt-4o-mini\",\"decision\":\"allow\",\"input_tokens\":$(( 800 + i * 50 )),\"output_tokens\":$(( 200 + i * 20 )),\"cost_microusd\":$(( 1500 + i * 300 )),\"step\":$i,\"agent_id\":\"agent://$DEMO_TRUST_DOMAIN/support/tier1\"},"
  done
  for i in 1 2 3 4; do
    off=$(( (5 - i) * 45000 ))
    # "budget_exceeded" is one of the cloud store's recognized budget-protection
    # decisions, so this last step registers as a real budget breach in
    # /v1/savings and /v1/incidents, not just a run with a blocked-looking label.
    dec="allow"; [ "$i" -eq 4 ] && dec="budget_exceeded"
    recs="$recs{\"ts_millis\":$(( now - off )),\"run_id\":\"demo-runaway\",\"model\":\"gpt-4o\",\"decision\":\"$dec\",\"input_tokens\":$(( 3000 + i * 400 )),\"output_tokens\":$(( 900 + i * 100 )),\"cost_microusd\":$(( 24000 + i * 6000 )),\"step\":$i,\"agent_id\":\"agent://$DEMO_TRUST_DOMAIN/batch/crawler\"},"
  done
  recs="${recs%,}"
  if curl -fsS -o /dev/null -X POST "http://127.0.0.1:$CLOUD_PORT/v1/ingest" \
       -H "Authorization: Bearer $CLOUD_KEY" -H "Content-Type: application/json" \
       -d "{\"records\":[$recs]}" 2>/dev/null; then
    log "seeded a short demo dataset into cloud (two runs) so the dashboard is not empty; pass --no-demo to skip"
  else
    warn "demo seed failed; the dashboard will just start empty."
  fi
}

# demo_traffic: a handful of real calls THROUGH the gateway, so the money plane
# demonstrates itself instead of being described.
#
# WHY THIS EXISTS, and it is the reason the record plane looked broken.
#
# Everything `seed_demo` and `seed_demo_fleet` produce is POSTed straight to
# cloud's `/v1/ingest`. That fills the dashboard, and it is honest about being
# synthetic, but it never touches the gateway, so the gateway never decides
# anything, so it writes NOTHING to the shared event bus. The record plane reads
# that bus. A stock `./up.sh` therefore sealed zero records and said so, which
# was accurate and useless: the one plane whose whole job is to prove what the
# others did had nothing to prove.
#
# So this sends traffic the gateway must rule on. The budget is deliberately
# small enough that the run crosses it partway: the first calls are allowed and
# metered, then the Breaker refuses the rest with HTTP 402 and emits
# `breaker_tripped` on the bus. That refusal is the record worth having, and it
# is a real one rather than a line somebody wrote into a file: fabricating the
# event stream is forbidden across this estate, because trailryx, heraldyx and
# idryx all read it as fact.
#
# Measured on this machine 2026-08-25 against the stub upstream: 6 calls on one
# run at a 0.10 USD cap gives 2 allowed and 4 refused, and the 4 refusals map to
# 4 records. The stub meters a fixed 1000 input / 500 output tokens per call, so
# the crossing point is arithmetic rather than luck.
#
# The answers are the gateway's own stub and the numbers are fictional, which it
# warns about at every start. That is the same bargain the rest of this sandbox
# makes, and the enforcement being demonstrated is real either way: the 402 is
# decided by the budget ledger, not by the upstream.
demo_traffic() {
  # A NEW run id per launcher run, and this is not cosmetic. The record plane's
  # own contract reads a run as one execution of an agent, so a constant here
  # would file every sandbox session anybody ever starts under one run: measured
  # on the second run of this very change, eight refusals from two sessions
  # twenty-six minutes apart answered a query for one run, and an auditor asking
  # "what happened in that run" would have been told a story about two.
  #
  # rand_hex is already how this launcher mints per-run values (the wardryx
  # approval secret, the scopyx credential), so this adds no new mechanism.
  local cap="0.10" run agent="agent://$DEMO_TRUST_DOMAIN/support/tier1"
  local i allowed=0 refused=0 code
  run="stackup-demo-$(rand_hex 4)"

  # The client secret reaches curl on stdin (-H @-), never on its command line,
  # where ps can read it. printf is a shell builtin, so the secret is on no argv.
  for i in 1 2 3 4 5 6; do
    code="$(printf 'x-fuse-key: %s\n' "$GATEWAY_CLIENT_SECRET" | curl -s -o /dev/null -w '%{http_code}' -m 5 \
      -X POST "http://127.0.0.1:$GATEWAY_PORT/v1/messages" \
      -H "content-type: application/json" \
      -H "x-fuse-run-id: $run" \
      -H "x-fuse-budget-usd: $cap" \
      -H "x-fuse-agent-id: $agent" \
      -H @- \
      -d '{"model":"claude-3-5-sonnet-20241022","max_tokens":64,"messages":[{"role":"user","content":"stack-up demonstration call"}]}' \
      2>/dev/null || echo "000")"
    case "$code" in
      200) allowed=$(( allowed + 1 )) ;;
      402) refused=$(( refused + 1 )) ;;
      # Anything else is neither, and saying so beats reporting a number that
      # counted a connection failure as enforcement.
      *) : ;;
    esac
  done

  if [ "$refused" -gt 0 ]; then
    log "governed traffic: $allowed call(s) allowed, then the Breaker refused $refused with HTTP 402 (budget $cap USD, run $run)"
  elif [ "$allowed" -gt 0 ]; then
    warn "governed traffic: $allowed call(s) went through and none was refused; the record plane will have less to seal than usual."
  else
    warn "governed traffic: the gateway answered nothing; skipping. The record plane will seal whatever the other planes wrote."
  fi
}

# seed_demo_fleet: like seed_demo above, but a richer, still clearly-labeled
# dataset for a prospect who wants to see a live, moving console without
# wiring up their own agents. Same mechanism as seed_demo (POST to cloud's
# /v1/ingest, Bearer $CLOUD_KEY, loopback CLOUD_PORT), just more of it: a
# believable single-org fleet of 16 agents across finance/sre/support/data,
# each with 3 runs, cache hits and model-router downgrades so "Governed
# savings" has real cache/router numbers, and two budget breaches (one small,
# one a runaway that racks up spend before getting caught) so an incident and
# prevented spend show. Cloud runs in-memory here, so this is fresh every run
# and nothing is written to disk - same as seed_demo.
#
# The dataset is generated by python3 (already required for the dashboard
# server and the engram/verdryx tools above, so this adds no new dependency)
# rather than built as one giant bash string like seed_demo's: escaping ~190
# JSON records safely in bash quoting would be its own source of bugs, and
# python3's json module does it for free. Deterministic: every timestamp
# offset, cost and decision below is a fixed literal or a fixed arithmetic
# step off `now` (the wall clock AT SEED TIME, exactly like seed_demo's own
# `now` anchor) - never random, never a second call to `date`.
#
# Every decision string used below (allow, cache_hit, budget_exceeded) is one
# of the 9 the cloud store actually recognises (Store::is_known_decision in
# tokenfuse's crates/cloud/src/store.rs); budget_exceeded is also a
# budget-protection reason (tokenfuse_core::savings::is_budget_protection), so
# three of them on one run_id both crosses the store's budget_exhausted
# incident threshold (>=3, IncidentConfig::budget_blocks) and adds to
# /v1/savings' blocked_spend_microusd - a real incident and real prevented
# spend, not just a run with a "blocked"-looking label.
seed_demo_fleet() {
  have python3 || {
    warn "python3 not found: cannot build the demo fleet dataset; falling back to the short demo seed."
    seed_demo
    return
  }

  local now gen rc line first_line n_agents n_runs n_calls batches sent

  now=$(( $(date +%s) * 1000 ))

  # stdout: first line is "AGENTS RUNS CALLS" for the summary log line below;
  # every following line is one compact-JSON ingest batch ({"records":[...]}).
  # Posting itself stays plain curl in the loop below, exactly like seed_demo.
  gen="$(python3 - "$now" "$DEMO_TRUST_DOMAIN" <<'PY'
import json
import sys

now = int(sys.argv[1])
trust_domain = sys.argv[2]
MICRO = 1_000_000
records = []


def rec(run_id, agent, unit, model, decision, ago_min, step, in_tok, out_tok, cost_usd, saved_usd=0.0):
    records.append({
        "ts_millis": now - int(round(ago_min * 60_000)),
        "run_id": run_id,
        "model": model,
        "decision": decision,
        "input_tokens": int(in_tok),
        "output_tokens": int(out_tok),
        "cost_microusd": int(round(cost_usd * MICRO)),
        "step": step,
        "agent_id": agent,
        "saved_microusd": int(round(saved_usd * MICRO)),
        "unit": unit,
    })


def agent_calls(team, role, model, base_cost, cost_step, in_base, out_base,
                 n_calls_per_run, cache_steps=(), router_steps=(), gap=3.0,
                 tail_block=None, in_step=30, out_step=10,
                 start_ago_per_run=None):
    """Emit the runs for one agent. `n_calls_per_run` has one entry per run (run 1
    oldest); `cache_steps`/`router_steps` are 1-based call indices, applied
    the same way in every run, that become a cache hit / router-downgraded
    allow instead of a plain allow. `tail_block`, if given, is
    (decision, count) and applies ONLY to the LAST (freshest) run: its final
    `count` calls become that blocked decision instead of allow - the
    "caught in the act" moment. Every offset is arithmetic on fixed indices
    and the passed-in `now`; nothing here reads the wall clock or a RNG."""
    agent = f"agent://{trust_domain}/{team}/{role}"
    runs = len(n_calls_per_run)
    if start_ago_per_run is None:
        # Spread runs across the last ~45 minutes, oldest run first, newest
        # run freshest - so the fleet looks active right up to "now".
        step_back = 45 // runs if runs > 1 else 0
        start_ago_per_run = [45 - step_back * (r - 1) for r in range(1, runs + 1)]
    for r in range(1, runs + 1):
        n = n_calls_per_run[r - 1]
        start_ago = start_ago_per_run[r - 1]
        run_id = f"fleet-{team}-{role}-{r}"
        block = tail_block if (tail_block and r == runs) else None
        block_decision, block_count = block or (None, 0)
        # Mild run-over-run cost creep so run 3 is not a carbon copy of run 1.
        run_cost = base_cost * (1 + 0.06 * (r - 1))
        for i in range(1, n + 1):
            ago = max(start_ago - gap * (i - 1), 0.5)
            cost = run_cost + cost_step * (i - 1)
            in_tok = in_base + in_step * (i - 1)
            out_tok = out_base + out_step * (i - 1)
            if block_decision and i > n - block_count:
                # A budget-protection block: cost_microusd is the AVOIDED
                # spend estimate (never charged, never counted as real
                # spend), which is what makes it show up as prevented spend.
                rec(run_id, agent, team, model, block_decision, ago, i, in_tok, out_tok, cost)
            elif i in cache_steps:
                # Served free from the semantic cache: no real charge, and
                # the full avoided cost is credited as cache savings.
                rec(run_id, agent, team, model, "cache_hit", ago, i, in_tok, out_tok, 0.0, saved_usd=cost)
            elif i in router_steps:
                # Router-downgraded to a cheaper model: still a real (smaller)
                # charge, plus the difference credited as router savings.
                kept = round(cost * 0.4, 6)
                rec(run_id, agent, team, model, "allow", ago, i, in_tok, out_tok, kept, saved_usd=round(cost - kept, 6))
            else:
                rec(run_id, agent, team, model, "allow", ago, i, in_tok, out_tok, cost)


# ---- the fleet: 16 agents across 4 teams, 3 runs each -----------------

# finance
agent_calls("finance", "invoice-matcher", "gpt-4o-mini",
            base_cost=0.0009, cost_step=0.0002, in_base=420, out_base=110,
            n_calls_per_run=[4, 4, 5])
agent_calls("finance", "close-bot", "gpt-4o",
            base_cost=0.012, cost_step=0.004, in_base=1400, out_base=380,
            n_calls_per_run=[3, 3, 4], tail_block=("budget_exceeded", 3))
agent_calls("finance", "fx-reconciler", "claude-3-5-haiku-20241022",
            base_cost=0.0013, cost_step=0.0002, in_base=500, out_base=140,
            n_calls_per_run=[3, 4, 3])
agent_calls("finance", "expense-auditor", "gpt-4o-mini",
            base_cost=0.0011, cost_step=0.0002, in_base=460, out_base=120,
            n_calls_per_run=[4, 5, 4], cache_steps={2, 4})

# sre
agent_calls("sre", "incident-triage", "claude-3-5-sonnet-20241022",
            base_cost=0.014, cost_step=0.003, in_base=1800, out_base=520,
            n_calls_per_run=[3, 3, 3])
agent_calls("sre", "log-summarizer", "gpt-4o-mini",
            base_cost=0.0008, cost_step=0.0001, in_base=900, out_base=90,
            n_calls_per_run=[5, 6, 5], cache_steps={2, 4})
agent_calls("sre", "runbook-executor", "gpt-4o",
            base_cost=0.013, cost_step=0.003, in_base=1500, out_base=400,
            n_calls_per_run=[3, 4, 3], router_steps={2})
# The runaway: two ordinary runs, then a third that spirals - cost climbing
# call over call - until three straight budget_exceeded blocks catch it.
agent_calls("sre", "batch-crawler", "gpt-4o",
            base_cost=0.02, cost_step=0.032, in_base=2600, out_base=700,
            n_calls_per_run=[3, 3, 12], gap=0.7, in_step=220, out_step=60,
            start_ago_per_run=[42, 22, 9],
            tail_block=("budget_exceeded", 3))

# support
agent_calls("support", "tier1-bot", "gpt-4o-mini",
            base_cost=0.0007, cost_step=0.0001, in_base=380, out_base=100,
            n_calls_per_run=[5, 6, 5], cache_steps={2, 5})
agent_calls("support", "tier2-escalation", "gpt-4o",
            base_cost=0.011, cost_step=0.002, in_base=1300, out_base=350,
            n_calls_per_run=[3, 3, 3])
agent_calls("support", "refund-assistant", "claude-3-5-haiku-20241022",
            base_cost=0.0013, cost_step=0.0002, in_base=520, out_base=150,
            n_calls_per_run=[3, 4, 3], router_steps={2})
agent_calls("support", "kb-search", "gpt-4o-mini",
            base_cost=0.0008, cost_step=0.0001, in_base=350, out_base=90,
            n_calls_per_run=[4, 5, 4], cache_steps={1, 3})

# data
agent_calls("data", "etl-monitor", "gpt-4o-mini",
            base_cost=0.0010, cost_step=0.0001, in_base=600, out_base=160,
            n_calls_per_run=[3, 4, 3])
agent_calls("data", "anomaly-detector", "claude-3-5-sonnet-20241022",
            base_cost=0.016, cost_step=0.003, in_base=2000, out_base=560,
            n_calls_per_run=[3, 3, 3])
agent_calls("data", "report-generator", "gpt-4o",
            base_cost=0.015, cost_step=0.003, in_base=1900, out_base=520,
            n_calls_per_run=[3, 3, 3], router_steps={2})
agent_calls("data", "pipeline-guard", "gpt-4o-mini",
            base_cost=0.0009, cost_step=0.0001, in_base=480, out_base=130,
            n_calls_per_run=[4, 4, 4], cache_steps={2, 4})

records.sort(key=lambda r: r["ts_millis"])  # oldest first; cosmetic only

n_agents = len({r["agent_id"] for r in records})
n_runs = len({r["run_id"] for r in records})
n_calls = len(records)

BATCH = 50
print(f"{n_agents} {n_runs} {n_calls}")
for i in range(0, len(records), BATCH):
    batch = records[i:i + BATCH]
    print(json.dumps({"records": batch}, separators=(",", ":")))
PY
)"
  rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$gen" ]; then
    warn "demo fleet generation failed (python3 exited $rc); falling back to the short demo seed."
    seed_demo
    return
  fi

  first_line=1
  batches=0
  sent=0
  while IFS= read -r line; do
    if [ "$first_line" -eq 1 ]; then
      read -r n_agents n_runs n_calls <<< "$line"
      first_line=0
      continue
    fi
    batches=$((batches + 1))
    if curl -fsS -o /dev/null -X POST "http://127.0.0.1:$CLOUD_PORT/v1/ingest" \
         -H "Authorization: Bearer $CLOUD_KEY" -H "Content-Type: application/json" \
         -d "$line" 2>/dev/null; then
      sent=$((sent + 1))
    fi
  done <<< "$gen"

  if [ "$batches" -gt 0 ] && [ "$sent" -eq "$batches" ]; then
    log "seeded demo fleet: ${n_agents:-0} agents, ${n_runs:-0} runs, ${n_calls:-0} calls (DEMO DATA); pass --no-demo to skip"
  elif [ "$sent" -gt 0 ]; then
    warn "demo fleet partially seeded ($sent/$batches batches); the dashboard will show a partial fleet."
  else
    warn "demo fleet seed failed; the dashboard will just start empty."
  fi
}

# --------------------------------------------------------------------------
# Preflight
# --------------------------------------------------------------------------

log "workspace: $WORKSPACE   state: $STACK_UP_HOME"

have git   || die "git is required (to fetch the service repos)."
have cargo || die "cargo (Rust, stable) is required to build tokenfuse. Install from https://rustup.rs"
have curl  || die "curl is required for health checks."

WANT_DASHBOARD=1
[ "$NO_DASHBOARD" -eq 1 ] && WANT_DASHBOARD=0
if [ "$WANT_DASHBOARD" -eq 1 ]; then
  if ! have npm || ! have node; then
    warn "node/npm not found: skipping the dashboard (the API on :$CLOUD_PORT still comes up)."
    WANT_DASHBOARD=0
  elif ! have python3; then
    warn "python3 not found: skipping the dashboard server (build tools present, but nothing to serve it)."
    WANT_DASHBOARD=0
  fi
fi

WANT_POLICY=1
WANT_IDENTITY=1
if [ "$ONLY_MONEY" -eq 1 ]; then
  WANT_POLICY=0; WANT_IDENTITY=0
elif ! have go; then
  warn "go not found: skipping wardryx + idryx (they are written in Go). Money plane still comes up."
  WANT_POLICY=0; WANT_IDENTITY=0
fi

# The notifier. It binds no port, so nothing here can collide, and it never
# opens a socket outward: on this launcher it is pinned to file mode, writing
# what it WOULD send to a file under ~/.stack-up. A local demonstration that
# can email a stranger's colleagues is not a demonstration, it is a surprise,
# and invariant 1 of this repo (loopback only) is about exactly that class of
# reach even though it is written about ports.
WANT_NOTIFY=1
if [ "$ONLY_MONEY" -eq 1 ] || [ "$NO_NOTIFY" -eq 1 ]; then
  WANT_NOTIFY=0
elif ! have go; then
  WANT_NOTIFY=0
fi

# The web-egress enforcement point. It binds loopback like everything else here,
# and unlike the others it is a thing agents call rather than a thing that
# watches: nothing fetches through it unless something asks it to.
#
# It needs the policy plane, and not as a nicety. scopyx fails CLOSED, so with
# no wardryx to ask it would refuse every fetch with a reason about the network,
# which is a demonstration of nothing.
WANT_EGRESS=1
if [ "$ONLY_MONEY" -eq 1 ] || [ "$NO_EGRESS" -eq 1 ]; then
  WANT_EGRESS=0
elif ! have go; then
  WANT_EGRESS=0
elif [ "$WANT_POLICY" -eq 0 ]; then
  WANT_EGRESS=0
fi

# The record plane. It reads what every plane above wrote, so it is not one of
# them: --only money skips it the same way it skips wardryx/idryx/heraldyx/
# scopyx. cargo is already mandatory above (tokenfuse needs it), so there is no
# separate `have cargo` check here the way there is `have go` below; what is
# NOT guaranteed is that the sibling repo exists or that this cargo is new
# enough for it, and both are handled the same way a missing Go tool's repo or
# a failed build are further down: warn and skip, never die.
WANT_RECORDS=1
[ "$ONLY_MONEY" -eq 1 ] && WANT_RECORDS=0

# The installed-not-started tools. Split by toolchain, because Go being absent
# says nothing about Python being absent - each half degrades on its own.
WANT_GO_TOOLS=1
WANT_PY_TOOLS=1
if [ "$ONLY_MONEY" -eq 1 ] || [ "$NO_TOOLS" -eq 1 ]; then
  WANT_GO_TOOLS=0; WANT_PY_TOOLS=0
else
  have go || { warn "go not found: skipping qryx, mockryx and agent-conform (they are written in Go)."; WANT_GO_TOOLS=0; }
  have python3 || { warn "python3 not found: skipping engram + verdryx (they are written in Python)."; WANT_PY_TOOLS=0; }
fi

# Mandatory ports must be free; optional ones are dropped if occupied.
port_busy "$GATEWAY_PORT" && die "port $GATEWAY_PORT (gateway) is already in use."
port_busy "$CLOUD_PORT"   && die "port $CLOUD_PORT (cloud) is already in use."
if [ "$WANT_DASHBOARD" -eq 1 ] && port_busy "$DASH_PORT"; then
  warn "port $DASH_PORT is busy: skipping the dashboard."
  WANT_DASHBOARD=0
fi
if [ "$WANT_POLICY" -eq 1 ] && port_busy "$WARDRYX_PORT"; then
  warn "port $WARDRYX_PORT is busy: skipping wardryx."
  WANT_POLICY=0
fi
# wardryx signs its approvals through keyryx, so a taken keyryx port takes wardryx
# with it. Checked here, before anything starts, like the wardryx port above.
if [ "$WANT_POLICY" -eq 1 ] && { port_busy "$KEYRYX_PORT" || port_busy "$KEYRYX_WITNESS_PORT"; }; then
  warn "port $KEYRYX_PORT or $KEYRYX_WITNESS_PORT is busy: skipping wardryx, which signs its approvals through keyryx."
  WANT_POLICY=0
fi
# keyryx is part of every install (invariant 30). It has work only where something is
# signed: an approval (the policy plane) or a sealed record (the record plane). --only
# money has neither, so it starts none. --without-keyryx turns it off by the flag.
WANT_KEYRYX=1
[ "$WITHOUT_KEYRYX" -eq 1 ] && WANT_KEYRYX=0
if [ "$WANT_POLICY" -eq 0 ] && [ "$WANT_RECORDS" -eq 0 ]; then
  WANT_KEYRYX=0
fi
if [ "$WANT_KEYRYX" -eq 1 ] && { port_busy "$KEYRYX_PORT" || port_busy "$KEYRYX_WITNESS_PORT"; }; then
  warn "port $KEYRYX_PORT or $KEYRYX_WITNESS_PORT is busy: skipping keyryx, so this run's record is not signed."
  WANT_KEYRYX=0
fi
if [ "$WANT_KEYRYX" -eq 1 ] && ! have go; then
  warn "go not found: keyryx is not built, so this run's record is not signed."
  WANT_KEYRYX=0
fi
if [ "$REPIN_RECORD_KEY" -eq 1 ] && [ "$WANT_KEYRYX" -eq 0 ]; then
  die "--repin-record-key needs keyryx running, and this run does not start it (--only money, or keyryx's ports or Go are not available); see the warning above."
fi
# keyryx_unavailable <why>: with the policy plane, keyryx is what wardryx signs through, so
# a keyryx that cannot be fetched or built stops the run. Without it, the record plane
# goes on and its record is not signed this run, which the closing output says (invariant 30).
keyryx_unavailable() {
  if [ "$WANT_POLICY" -eq 1 ]; then
    die "$1. wardryx signs its approvals through keyryx, and the stand will not run without it."
  fi
  warn "$1; this run's record is not signed."
  WANT_KEYRYX=0
}
# The record seal's pin (invariant 31). trailryx v1.5.0 signs only under the key its
# TRAILRYX_KEYRYX_KID names, and refuses to start without one, so the pin is taken from custody
# itself: custody's trailryx-root key set and its state. The launcher never picks a key on its own.
# At install the set must hold exactly one ES384 key and it must be the active one. A kept pin is
# kept only while it is still the active key, so a rotation is never followed silently; the
# operator moves the pin with --repin-record-key. A refusal sets KEYRYX_RECORD_KID_WHY and the
# record is not signed this run. The key set and the state are never logged: the kid is a public
# thumbprint, and only the kid is printed.
KEYRYX_RECORD_KID=""
KEYRYX_RECORD_KID_WHY=""
KEYRYX_RECORD_KID_FILE="$KEYRYX_DIR/trailryx.kid"
record_key_pin() {
  local keyset_json state_json verdict kid
  keyset_json="$(curl -fsS --max-time 5 "http://127.0.0.1:$KEYRYX_PORT/v1/jwks/trailryx-root" 2>/dev/null)" \
    || { KEYRYX_RECORD_KID_WHY="custody did not answer its trailryx-root key set"; return 1; }
  state_json="$(curl -fsS --max-time 5 "http://127.0.0.1:$KEYRYX_PORT/v1/state" 2>/dev/null)" \
    || { KEYRYX_RECORD_KID_WHY="custody did not answer its state"; return 1; }
  verdict="$(KEYSET_JSON="$keyset_json" STATE_JSON="$state_json" python3 - "$KEYRYX_RECORD_KID_FILE" "$REPIN_RECORD_KEY" 2>/dev/null <<'PY'
import base64, hashlib, json, os, re, sys

pin_path, repin = sys.argv[1], sys.argv[2] == "1"

def refuse(why):
    print("REFUSE " + why)
    sys.exit(0)

def unb64(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))

def thumbprint(key):
    canon = json.dumps({"crv": "P-384", "kty": "EC", "x": key["x"], "y": key["y"]}, separators=(",", ":"), sort_keys=True)
    return base64.urlsafe_b64encode(hashlib.sha256(canon.encode()).digest()).rstrip(b"=").decode()

try:
    keyset = json.loads(os.environ["KEYSET_JSON"])
    state = json.loads(os.environ["STATE_JSON"])
except Exception:
    refuse("custody answered a document that is not JSON")

keys = keyset.get("keys") if isinstance(keyset, dict) else None
if not isinstance(keys, list):
    refuse("the trailryx-root key set in custody has no keys array")

es384 = []
for key in keys:
    if not isinstance(key, dict) or key.get("kty") != "EC" or key.get("crv") != "P-384":
        continue
    try:
        sized = len(unb64(key["x"])) == 48 and len(unb64(key["y"])) == 48
    except Exception:
        sized = False
    if not sized or key.get("kid") != thumbprint(key):
        refuse("a P-384 key in the trailryx-root key set in custody has a kid that is not its RFC 7638 thumbprint")
    es384.append(key["kid"])

entries = state.get("keys", []) if isinstance(state, dict) else []
active = None
for entry in entries:
    if isinstance(entry, dict) and entry.get("name") == "trailryx-root":
        active = entry.get("active_kid")
if not active:
    refuse("custody names no active trailryx-root key in its state")

if not repin and os.path.exists(pin_path):
    with open(pin_path) as fh:
        pinned = fh.read().strip()
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", pinned):
        refuse("the pin on disk is not a 43-character thumbprint: " + pin_path)
    if pinned != active:
        refuse("the pinned key is not the active key custody signs with, so the record would be refused; rotate on purpose with --repin-record-key once custody has moved on")
    if pinned not in es384:
        refuse("the pinned key is not in custody key set for trailryx-root")
    print("KEEP " + pinned)
    sys.exit(0)

if repin:
    if active not in es384:
        refuse("the active trailryx-root key is not an ES384 key in the key set in custody")
    print("PIN " + active)
    sys.exit(0)

if len(es384) == 0:
    refuse("the trailryx-root key set in custody holds no ES384 key, and the pin takes exactly one")
if len(es384) > 1:
    refuse("the key set holds " + str(len(es384)) + " ES384 keys, and the pin takes exactly one at install")
if es384[0] != active:
    refuse("the one ES384 key in the trailryx-root key set in custody is not the active key")
print("PIN " + active)
PY
)" || verdict="REFUSE the pin check could not run"
  case "$verdict" in
    "KEEP "*)   kid="${verdict#KEEP }" ;;
    "PIN "*)    kid="${verdict#PIN }" ;;
    "REFUSE "*) KEYRYX_RECORD_KID_WHY="${verdict#REFUSE }"; return 1 ;;
    *)          KEYRYX_RECORD_KID_WHY="the pin check did not answer"; return 1 ;;
  esac
  if [ "${verdict%% *}" = "PIN" ]; then
    if ! ( umask 077; printf '%s\n' "$kid" > "$KEYRYX_RECORD_KID_FILE" ) || ! chmod 600 "$KEYRYX_RECORD_KID_FILE"; then
      KEYRYX_RECORD_KID_WHY="could not write the pin to $KEYRYX_RECORD_KID_FILE"
      return 1
    fi
    log "record seal: pinned trailryx-root's active key $kid, the kid trailryx v1.5.0 signs under ($KEYRYX_RECORD_KID_FILE)"
  else
    log "record seal: kept the pinned kid $kid, trailryx-root's active key"
  fi
  KEYRYX_RECORD_KID="$kid"
  return 0
}
# keyryx is built from the pin table (invariant 29): pinned_repo clones the release tag and
# refuses any checkout that is not the pinned commit. Built here, before the block that
# starts it, so a build that cannot happen is one decision and not a stop in the middle.
KEYRYX_BIN="$BIN_DIR/keyryx"
if [ "$WANT_KEYRYX" -eq 1 ]; then
  read -r KEYRYX_TAG KEYRYX_COMMIT <<<"$(pin_of keyryx)"
  if ! KEYRYX_REPO="$(pinned_repo keyryx)"; then
    keyryx_unavailable "could not fetch keyryx $KEYRYX_TAG"
  elif foreign_binary keyryx; then
    die "$KEYRYX_BIN was installed by another tool, and this launcher builds keyryx $KEYRYX_TAG; remove it or run again with --force-install."
  elif installed_by_us keyryx && [ "$(cat "$MARKERS_DIR/.keyryx-commit" 2>/dev/null)" = "$KEYRYX_COMMIT" ]; then
    log "keyryx: $KEYRYX_TAG already built, skipping build"
  else
    log "keyryx: building $KEYRYX_TAG (Go)"
    if ! ( cd "$KEYRYX_REPO" && go build -o "$BUILD_DIR/keyryx" ./cmd/keyryx ) \
       || ! install_binary keyryx "$BUILD_DIR/keyryx"; then
      keyryx_unavailable "keyryx build failed. See the build output above"
    else
      printf '%s\n' "$KEYRYX_COMMIT" > "$MARKERS_DIR/.keyryx-commit"
    fi
  fi
fi
if [ "$WANT_IDENTITY" -eq 1 ] && port_busy "$IDRYX_PORT"; then
  warn "port $IDRYX_PORT is busy: skipping idryx."
  WANT_IDENTITY=0
fi

# --typed-risk-signal was asked for by name, so what it needs is a refusal here
# and not a quiet drop to a smaller stack like the optional planes: no wardryx
# (no Go, or its port taken) leaves the proxy nothing to sit in front of, and a
# taken proxy port would make the broker's wardryx URL point at somebody else.
if [ "$TYPED_RISK_SIGNAL" -eq 1 ]; then
  [ "$WANT_POLICY" -eq 1 ] \
    || die "--typed-risk-signal needs wardryx, and wardryx is not going to run (no Go toolchain, or port $WARDRYX_PORT is busy; see the warning above)."
  port_busy "$TYPRYX_PROXY_PORT" \
    && die "port $TYPRYX_PROXY_PORT (typryx wardryx-proxy) is already in use."
fi

# The bus directory is made here, as this user, before any service starts. Every
# writer this launcher starts runs as this user, and agent-stack-go v2 creates a
# stream only in a directory its own uid owns (CLAUDE.md invariant 25). Nothing
# below may chown, chgrp or sudo it: scripts/bus-is-operator-owned.sh holds that.
mkdir -p "$EVENTS_DIR" "$LOGS_DIR" "$PIDS_DIR" "$REPOS_DIR" "$MARKERS_DIR" "$BUILD_DIR"

# Hand the trust domain to the scheduled seal. routines.sh reads this file at
# load; the alternative, an exported variable, reaches a run by hand and never
# reaches a timer, because neither generated unit passes environment through.
# One line, no shell in it, so nothing here becomes a code channel the way the
# routines config already is.
printf '%s\n' "$DEMO_TRUST_DOMAIN" > "$STACK_UP_HOME/trust-domain"
# The shared home may not exist yet, and if we are the ones creating it we
# create it closed: it accumulates an event stream and, under `taipan`, dev
# bearer keys. An existing one is never re-chmod'ed - its permissions are its
# owner's business, not ours.
if [ ! -d "$TAIPAN_HOME" ]; then
  mkdir -p "$TAIPAN_HOME" && chmod 700 "$TAIPAN_HOME"
fi
mkdir -p "$BIN_DIR" || die "could not create $BIN_DIR"
: > "$EVENTS_FILE"

trap cleanup EXIT
trap 'cleanup 0' INT TERM

# --------------------------------------------------------------------------
# Build + start: tokenfuse gateway + cloud (mandatory)
# --------------------------------------------------------------------------

TF_REPO="$(pinned_repo tokenfuse)" || die "could not fetch tokenfuse at its pinned release (see the pin table)."

migrate_legacy tokenfuse-gateway
migrate_legacy tokenfuse-cloud
GATEWAY_BIN="$BIN_DIR/tokenfuse-gateway"
CLOUD_BIN="$BIN_DIR/tokenfuse-cloud"
if foreign_binary tokenfuse-gateway || foreign_binary tokenfuse-cloud; then
  # A && B || C here is deliberate, not the if-then-else SC2015 warns about:
  # C is `die`, which exits either way B could make this false (A itself
  # false, or A true and B false), so there is no case where C runs on
  # success and no case where it is skipped on failure.
  # shellcheck disable=SC2015
  [ -x "$GATEWAY_BIN" ] && [ -x "$CLOUD_BIN" ] \
    || die "tokenfuse: $BIN_DIR holds another tool's install but not both binaries; move it aside or pass --force-install."
  log "tokenfuse: gateway + cloud already installed by another tool; using those"
elif installed_by_us tokenfuse-gateway && installed_by_us tokenfuse-cloud \
   && ! stale_paths "$MARKERS_DIR/.marker-tokenfuse" "$TF_REPO/crates" "$TF_REPO/Cargo.toml" "$TF_REPO/Cargo.lock"; then
  log "tokenfuse: gateway + cloud up to date, skipping build"
else
  log "tokenfuse: building gateway + cloud (Rust release; the first build can take several minutes)"
  ( cd "$TF_REPO" && cargo build --release -p tokenfuse-gateway -p tokenfuse-cloud ) \
    || die "tokenfuse build failed."
  install_binary tokenfuse-gateway "$TF_REPO/target/release/tokenfuse" || die "could not install the gateway binary."
  install_binary tokenfuse-cloud "$TF_REPO/target/release/tokenfuse-cloud" || die "could not install the cloud binary."
  : > "$MARKERS_DIR/.marker-tokenfuse"
fi

# A binary that is not part of this launcher's own build can be older than the
# settings it is about to be handed (a gateway another tool installed, built
# before tokenfuse v1.5.0). An older gateway ignores TOKENFUSE_MAX_RUN_BUDGET_USD
# without a word, which is exactly a ceiling that looks set and is not. Judged by
# the setting's name being in the binary, the same way for the gateway here and
# for typryx's proxy below, so nothing is executed to ask.
# bin_reads_setting <binary> <NAME> -> 0 if the binary carries that setting's name.
bin_reads_setting() {
  [ -f "$1" ] && grep -qa -- "$2" "$1" 2>/dev/null
}

if ! bin_reads_setting "$GATEWAY_BIN" TOKENFUSE_MAX_RUN_BUDGET_USD; then
  if [ "$RUN_BUDGET_CEILING_ASKED" -eq 1 ]; then
    die "--run-budget-ceiling needs a gateway built from tokenfuse v1.5.0 or newer, and $GATEWAY_BIN does not read TOKENFUSE_MAX_RUN_BUDGET_USD, so the ceiling would be ignored. Update the tokenfuse checkout ($TF_REPO) and run again with --force-install if another tool installed it."
  fi
  warn "the gateway at $GATEWAY_BIN predates tokenfuse v1.5.0 and ignores TOKENFUSE_MAX_RUN_BUDGET_USD: a caller still chooses its own per-run budget. Update the tokenfuse checkout ($TF_REPO) and run with --force-install to get the $RUN_BUDGET_CEILING_USD USD ceiling."
fi

# Prepare wardryx wiring before the gateway starts, so the gateway can consult
# it from the moment it comes up (matches the taipan ordering). The gateway is
# started with TOKENFUSE_WARDRYX_FAILMODE=closed, so when wardryx is silent it
# refuses every decision rather than allowing it (tokenfuse's own default is
# open). Once this is wired, a wardryx that does not come up stops the launcher
# below; it is never left out while the gateway still points at it.
# scripts/wardryx-fails-closed.sh holds both halves.
WARDRYX_URL=""
if [ "$WANT_POLICY" -eq 1 ]; then
  WARDRYX_URL="http://127.0.0.1:$WARDRYX_PORT"
  cat > "$POLICY_FILE" <<'YAML'
# Seeded by stack-up. Scoped to the mockryx fire-drill rehearsal identities
# only (agent://mockryx.local/*) so it never governs your own agents. Replace
# this file, or point wardryx at your own, for anything beyond a demo.
- name: stack-up-demo-require-human-approval
  target: "agent://mockryx.local/*"
  require_human_above_usd: 1.0
- name: stack-up-demo-deny-shell-exec
  target: "agent://mockryx.local/*"
  deny_tool:
    - shell_exec
YAML
fi

# gateway: enforce mode, agent-event export on, reporting to the local cloud,
# wardryx wired if enabled.
# SIGINT specifically on stop so its buffered Parquet trace flushes.
#
# TOKENFUSE_CLOUD_URL/KEY are what connect the gateway to the cloud we just
# started: the gateway's CloudSink POSTs every settled call to
# `{base}/v1/ingest`, and without them it silently ships nowhere. That was the
# state until 2026-07-21, and it is why this script used to seed a demo
# dataset "so the dashboard is not empty" - the dashboard COULD not fill up,
# because the pipe between the two processes it had just started was never
# connected. Real traffic (18 metered calls) left /v1/runs empty; with these
# two lines the same traffic shows up as real runs with real spend. The KEY is
# this run's CLOUD_KEY, the one the cloud below is started with: a key the cloud
# does not hold is a 401 on every push, which only the gateway's own log shows.
# TOKENFUSE_ALLOW_STUB is neither optional nor cosmetic: with neither it nor a
# TOKENFUSE_UPSTREAM, the gateway REFUSES TO START and this launcher dies at
# "gateway did not come up". tokenfuse made the stub opt-in on 2026-07-25
# ("gateway: refuse to start rather than invent usage"), because a gateway
# answering from a built-in stub meters a fixed 1000 input / 500 output tokens
# as real spend, so both the model answers and the money would be invented.
# Nothing in this launcher moved with it.
#
# It stayed invisible here for a month for the worst possible reason: a gateway
# binary installed before that day starts perfectly well without either
# variable, so a maintainer's own laptop kept working while a stranger cloning
# this repository had their very first command fail. That stranger is the whole
# audience of this file.
#
# taipan hit exactly this, one repository along, and dates its own fix: neither
# variable set from 2026-07-25 until 2026-08-20. The lesson was learned there
# and never swept across the estate. `scripts/gateway-decides-its-upstream.sh`
# is that sweep made mechanical, so the next precondition cannot land the same
# way.
#
# The stub is the right answer HERE and only here. There is no provider
# credential in a sandbox, every figure this launcher shows is already a labeled
# demo, and the gateway warns at every start that its numbers are fictional. A
# deployment that meters real traffic sets TOKENFUSE_UPSTREAM instead, which is
# what stack-single and stack-k8s do.
# --------------------------------------------------------------------------
# Vouchryx (optional, --with-delegation): the delegation-token service.
#
# WHY THIS IS OPT-IN AND STARTS HERE. The gateway reads its delegation
# configuration once, at startup, and a JWKS it cannot read is a hard exit
# rather than a warning: a door reporting itself open while refusing every
# token is the failure this whole plane exists to avoid. So vouchryx has to be
# up, and its public keys on disk, BEFORE the gateway starts. That ordering is
# the only reason this block sits above the gateway rather than beside the
# other optional planes.
#
# WHAT IT COSTS TO LEAVE OFF, said plainly, because "optional" reads as
# "cosmetic". With the door shut, `chainproof::resolve` returns a CLAIMED
# chain: `x-fuse-on-behalf-of` is whatever the caller typed. wardryx has rules
# that read that chain, so a depth cap then caps a number the caller chose and
# `deny_if_chain_unproven` denies on the strength of an assertion. Off is the
# safe default only because nothing pretends otherwise.
DELEG_ENV=()
if [ "$WITH_DELEGATION" -eq 1 ]; then
  VOUCHRYX_REPO="$(pinned_repo vouchryx)" || { warn "could not fetch vouchryx; skipping delegation."; WITH_DELEGATION=0; }
fi
if [ "$WITH_DELEGATION" -eq 1 ]; then
  migrate_legacy vouchryx
  VOUCHRYX_BIN="$BIN_DIR/vouchryx"
  if foreign_binary vouchryx; then
    log "vouchryx: already installed by another tool; using $VOUCHRYX_BIN"
  elif installed_by_us vouchryx && ! stale_paths "$MARKERS_DIR/.marker-vouchryx" "$VOUCHRYX_REPO/cmd" "$VOUCHRYX_REPO/internal" "$VOUCHRYX_REPO/go.mod"; then
    log "vouchryx: up to date, skipping build"
  else
    log "vouchryx: building (Go)"
    if ! ( cd "$VOUCHRYX_REPO" && go build -o "$BUILD_DIR/vouchryx" ./cmd/vouchryx && go build -o "$BUILD_DIR/vouchryx-demo" ./cmd/vouchryx-demo ) \
       || ! install_binary vouchryx "$BUILD_DIR/vouchryx" \
       || ! install_binary vouchryx-demo "$BUILD_DIR/vouchryx-demo"; then
      warn "vouchryx build failed; skipping delegation."; WITH_DELEGATION=0
    else
      : > "$MARKERS_DIR/.marker-vouchryx"
    fi
  fi
fi
if [ "$WITH_DELEGATION" -eq 1 ]; then
  # Three keys, minted by vouchryx's own reference client rather than by
  # openssl here: the service refuses a JWKS whose key has no `kid`, and the
  # client is what knows that. Minting them here in shell would be this
  # launcher holding an opinion about another repository's key format.
  #
  # `idp` stands in for the customer's identity provider, which a sandbox does
  # not have. That is the honest shape of the compromise: nothing here is a way
  # to run delegation in production, where the subject and actor tokens come
  # from an IdP somebody else operates.
  DELEG_DIR="$STACK_UP_HOME/delegation"
  mkdir -p "$DELEG_DIR"
  # Demo JWT signing keys live here; same posture as $TAIPAN_HOME above.
  chmod 700 "$DELEG_DIR"
  if [ ! -f "$DELEG_DIR/signing.pem" ]; then
    log "vouchryx: minting a demo issuer, a signing key and a caller key"
    # The demo issuer gets a readable kid because it is named in
    # VOUCHRYX_TRUSTED_ISSUERS below and an operator has to match the two by
    # eye. The other two default to their own thumbprint, which is what a
    # rotation wants: derived from the key, so two never collide.
    if ! "$BIN_DIR/vouchryx-demo" keygen -out "$DELEG_DIR/idp" -kid stack-up-idp > /dev/null 2>&1; then
      warn "could not mint the demo issuer key; skipping delegation."; WITH_DELEGATION=0
    fi
    for k in signing holder; do
      [ "$WITH_DELEGATION" -eq 1 ] || break
      if ! "$BIN_DIR/vouchryx-demo" keygen -out "$DELEG_DIR/$k" > /dev/null 2>&1; then
        warn "could not mint the $k key; skipping delegation."; WITH_DELEGATION=0; break
      fi
    done
  fi

  # The revocation key, checked independently of the signing.pem guard above:
  # an operator upgrading an existing $DELEG_DIR already has signing.pem, so
  # that guard never fires again, and this key would never get minted if it
  # were nested inside it. Reused on every later run, like the three keys
  # above, and never rotated by this launcher: rotating it would not revoke
  # anything, it would only make a revocation an operator already recorded
  # under the old key unreachable through the new one.
  #
  # 32 random bytes as lowercase hex, the plain shape VOUCHRYX_REVOKE_KEYS
  # expects (vouchryx README, "Configuration"): a bearer credential, not a
  # signing key, so vouchryx-demo (which only mints EC keys) is the wrong tool
  # here. `umask 077` first, so the file is born 0600 and is never briefly
  # world-readable between create and chmod.
  if [ "$WITH_DELEGATION" -eq 1 ] && [ ! -f "$DELEG_DIR/revoke.key" ]; then
    log "vouchryx: minting a revocation key"
    if ! ( umask 077 && od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$DELEG_DIR/revoke.key" ); then
      warn "could not mint the revocation key; skipping delegation."; WITH_DELEGATION=0
      rm -f "$DELEG_DIR/revoke.key"
    fi
  fi
fi
if [ "$WITH_DELEGATION" -eq 1 ]; then
  log "starting vouchryx on :$VOUCHRYX_PORT (demo issuer, 5 min tokens)"
  # VOUCHRYX_REVOCATIONS_PATH is what makes a revocation survive the restart
  # below: vouchryx syncs it to this file before POST /v1/revoke answers 200,
  # and restores from it at startup (vouchryx CLAUDE.md invariant 17). Losing
  # this path is not a smaller version of delegation, it is delegation that
  # forgets every revocation the moment the process restarts, which is the
  # exact failure this block exists to close.
  #
  # VOUCHRYX_REVOKE_KEYS is read straight from the key file into the child's
  # environment, never through a named variable of this script's own: nothing
  # here logs it, and nothing here needs to hold it a moment longer than the
  # one assignment that hands it to vouchryx.
  #
  # The demo issuer's line ends in `|unbound`. vouchryx v0.5.0 and later refuse a
  # subject token with no cnf.jkt unless its issuer line says so, and the demo IdP
  # sends such tokens (vouchryx-demo keygen says so). This marker is the demo's
  # alone; scripts/demo-issuer-is-unbound.sh holds it (CLAUDE.md invariant 24).
  VOUCHRYX_ADDR="127.0.0.1:$VOUCHRYX_PORT" \
  VOUCHRYX_ISSUER="http://127.0.0.1:$VOUCHRYX_PORT" \
  VOUCHRYX_SIGNING_KEY="$DELEG_DIR/signing.pem" \
  VOUCHRYX_TRUSTED_ISSUERS="https://idp.stack-up.local|http://127.0.0.1:$VOUCHRYX_PORT|$DELEG_DIR/idp.jwks.json|unbound" \
  VOUCHRYX_EVENTS_PATH="$EVENTS_DIR/vouchryx.ndjson" \
  VOUCHRYX_REVOCATIONS_PATH="$DELEG_DIR/revocations.ndjson" \
  VOUCHRYX_REVOKE_KEYS="$(cat "$DELEG_DIR/revoke.key")" \
    "$VOUCHRYX_BIN" > "$LOGS_DIR/vouchryx.log" 2>&1 &
  register vouchryx "$!" TERM
  if wait_health vouchryx "$VOUCHRYX_PORT" "$!" "/.well-known/jwks.json"; then
    # Its public keys, fetched rather than derived: what the gateway must trust
    # is what this service actually publishes, and reading it back is the only
    # thing that proves the two agree.
    if curl -fsS -o "$DELEG_DIR/vouchryx.jwks.json" \
         "http://127.0.0.1:$VOUCHRYX_PORT/.well-known/jwks.json" 2>/dev/null; then
      DELEG_ENV=(
        "TOKENFUSE_DELEGATION_ISSUER=http://127.0.0.1:$VOUCHRYX_PORT"
        "TOKENFUSE_DELEGATION_JWKS=$DELEG_DIR/vouchryx.jwks.json"
        "TOKENFUSE_DELEGATION_URL=http://127.0.0.1:$GATEWAY_PORT"
        "TOKENFUSE_DELEGATION_REVOCATIONS=http://127.0.0.1:$VOUCHRYX_PORT/v1/revocations"
        "TOKENFUSE_DELEGATION_REVOCATIONS_INTERVAL_MS=1000"
      )
    else
      warn "vouchryx is up but its JWKS could not be read; the gateway's door stays shut."
      WITH_DELEGATION=0
    fi
  else
    warn "vouchryx did not come up; the gateway's door stays shut."
    WITH_DELEGATION=0
  fi
fi

# The gateway's declassify key, minted fresh for this run and handed to the
# gateway through its process environment only (see the two starts below), the
# way every other per-run key here is.
#
# POST /v1/fuse/declassify lifts a run's taint label, the release valve for the
# gateway's agent firewall. It is not behind the admin key; its own key,
# TOKENFUSE_DECLASSIFY_KEY (presented as `x-fuse-declassify-key`), is OPTIONAL in
# the gateway, and with it unset anything that can reach the gateway port can
# clear a run, recorded only as `authenticated: false`. Nothing in this stack
# calls the endpoint, so a key only this operator was shown closes it by default
# and breaks nothing.
#
# The refusal below is load-bearing, not tidiness: the gateway reads an EMPTY
# value as unset, so a mint that quietly produced nothing would start the
# gateway with the endpoint open and report nothing.
# scripts/declassify-is-keyed.sh holds both halves.
GATEWAY_DECLASSIFY_KEY="$(rand_hex 24)"
[ -n "$GATEWAY_DECLASSIFY_KEY" ] \
  || die "could not mint the gateway's declassify key (no openssl, and /dev/urandom gave nothing); refusing to start a gateway whose declassify endpoint would be open."

# The gateway's admin routes: GET /v1/runs, POST /v1/runs/{id}/kill, GET /v1/keys,
# GET /v1/policy-plane and GET /v1/agent-ids. With TOKENFUSE_ADMIN_KEYS unset, any
# process on this machine can call them, and the kill switch is one of them. So
# the gateway gets a key minted for this run, the same way as the others above.
# The value goes to a 0600 file in the state directory, and the summary names
# that file and never prints the value. scripts/admin-keys-are-per-run.sh holds
# every half of this.
GATEWAY_ADMIN_KEY="$(rand_hex 24)"
[ -n "$GATEWAY_ADMIN_KEY" ] \
  || die "could not mint the gateway's admin key (no openssl, and /dev/urandom gave nothing); refusing to start a gateway whose admin routes would be open."
GATEWAY_ADMIN_KEY_FILE="$STACK_UP_HOME/gateway-admin.key"
rm -f "$GATEWAY_ADMIN_KEY_FILE"
if ! ( umask 077; printf '%s\n' "$GATEWAY_ADMIN_KEY" > "$GATEWAY_ADMIN_KEY_FILE" ) \
   || ! chmod 600 "$GATEWAY_ADMIN_KEY_FILE"; then
  die "could not write $GATEWAY_ADMIN_KEY_FILE; refusing to start a gateway whose admin key nobody could read."
fi

# The gateway's client keys: who may send it a call. With TOKENFUSE_CLIENT_KEYS
# unset, tokenfuse admits every caller, so the metered door would take a call from
# any process on this machine. The spec is "secret:key_id" (tokenfuse's
# clientkeys.rs). The secret is minted for this run and the key id is this demo's.
# The spec is one minted value, so the refusal below covers all of it. The demo's
# own calls present the secret as x-fuse-key, and the secret goes to a 0600 file
# the summary names. scripts/postures-are-held.sh holds every half of this.
GATEWAY_CLIENT_KEYS="$(rand_hex 24):stack-up-demo"
[ -n "$GATEWAY_CLIENT_KEYS" ] \
  || die "could not mint the gateway's client keys (no openssl, and /dev/urandom gave nothing); refusing to start a gateway that would admit every caller."
GATEWAY_CLIENT_SECRET="${GATEWAY_CLIENT_KEYS%%:*}"
GATEWAY_CLIENT_KEY_FILE="$STACK_UP_HOME/gateway-client.key"
rm -f "$GATEWAY_CLIENT_KEY_FILE"
if ! ( umask 077; printf '%s\n' "$GATEWAY_CLIENT_SECRET" > "$GATEWAY_CLIENT_KEY_FILE" ) \
   || ! chmod 600 "$GATEWAY_CLIENT_KEY_FILE"; then
  die "could not write $GATEWAY_CLIENT_KEY_FILE; refusing to start a gateway whose client key nobody could read."
fi

# wardryx's keys for this run. The gateway, the MCP broker and scopyx are
# enforcement points: each asks wardryx for decisions, and wardryx answers an
# enforcement point only in the pep role. The built-in devkey literal is public in
# this repository and is an admin on wardryx whenever no real key is set, so it is
# no longer handed to anything, and WARDRYX_ALLOW_DEVKEY is not set. The admin key
# is for the operator's policy changes, so it goes to a 0600 file, not the terminal.
WARDRYX_PEP_KEY="$(rand_hex 24)"
[ -n "$WARDRYX_PEP_KEY" ] \
  || die "could not mint wardryx's enforcement-point key (no openssl, and /dev/urandom gave nothing); refusing to start a policy plane that nothing could call."
WARDRYX_ADMIN_KEY="$(rand_hex 24)"
[ -n "$WARDRYX_ADMIN_KEY" ] \
  || die "could not mint wardryx's admin key (no openssl, and /dev/urandom gave nothing); refusing to start a policy plane that anybody could change."
WARDRYX_ADMIN_KEY_FILE="$STACK_UP_HOME/wardryx-admin.key"
rm -f "$WARDRYX_ADMIN_KEY_FILE"
if ! ( umask 077; printf '%s\n' "$WARDRYX_ADMIN_KEY" > "$WARDRYX_ADMIN_KEY_FILE" ) \
   || ! chmod 600 "$WARDRYX_ADMIN_KEY_FILE"; then
  die "could not write $WARDRYX_ADMIN_KEY_FILE; refusing to start a policy plane whose admin key nobody could read."
fi

# The cloud's key for this run: ONE key, used everywhere this launcher talks to
# the cloud. The cloud is started with it as TOKENFUSE_CLOUD_KEYS
# "<key>:default:admin" (the same org, role and no-site the old fallback had),
# the gateway reports to the cloud with it (TOKENFUSE_CLOUD_KEY), the demo seed
# posts with it, and the dashboard link and the summary carry it.
#
# It used to be the literal bearer `devkey`, which the cloud accepted as admin
# when started with an empty key set and TOKENFUSE_CLOUD_ALLOW_DEVKEY=1. That
# fallback is gone from tokenfuse (tokenfuse#380): a cloud started with the
# variable set refuses to start (exit 2), and an empty key set authenticates
# nobody. A key written into a public repository is no key, so it is minted per
# run here, like the declassify key above, unless the operator set
# STACK_UP_CLOUD_KEY (checked at argument parsing, resolve_cloud_key).
#
# Minted HERE, above the first gateway start, because the gateway starts before
# the cloud and is handed the key at its start. The refusal on empty follows:
# an empty key would start a cloud that answers every request 401 while the
# launcher reports a healthy stand. scripts/cloud-key-is-per-run.sh holds this.
CLOUD_KEY="${STACK_UP_CLOUD_KEY:-$(rand_hex 16)}"
[ -n "$CLOUD_KEY" ] \
  || die "could not mint the cloud's key (no openssl, and /dev/urandom gave nothing); refusing to start a cloud that would authenticate nobody."

# The key is written to a 0600 file and never printed (invariant 26). The
# dashboard link and a curl by hand both read it from there. umask 077 first, so
# the file is never world-readable between create and chmod.
CLOUD_KEY_FILE="$STACK_UP_HOME/cloud-key"
rm -f "$CLOUD_KEY_FILE"
if ! ( umask 077; printf '%s\n' "$CLOUD_KEY" > "$CLOUD_KEY_FILE" ) \
   || ! chmod 600 "$CLOUD_KEY_FILE"; then
  die "could not write $CLOUD_KEY_FILE; refusing to start a stand whose cloud key nobody could read."
fi

# Before the gateway, and the order is not cosmetic. A gateway configured with a
# control plane admits nothing a budget governs until it has read the Cloud's
# money state (tokenfuse invariant 103, its seedgate.rs): until then every call
# that carries a run id is refused 503 seed_pending in enforce. Started after
# the gateway, the Cloud was not listening for the startup seed, and the demo's
# calls landed in that gap (measured on a Linux bring-up 2026-10-19: all six
# 503, the summary said the gateway answered nothing). The Cloud needs nothing
# the gateway makes. scripts/demo-runs-after-its-planes.sh holds the order.
# cloud: one key, this run's CLOUD_KEY, as org `default`, role `admin`, no site.
# The dashboard link below carries the same key, so it still connects with one
# click. TOKENFUSE_CLOUD_ALLOW_DEVKEY is NOT set: tokenfuse#380 removed the
# fallback it enabled, and a cloud that sees it now refuses to start (exit 2).
# A prefix assignment, so the key is in the cloud's environment and on no
# command line.
log "starting cloud on :$CLOUD_PORT (a key minted for this run)"
PORT="$CLOUD_PORT" \
TOKENFUSE_CLOUD_KEYS="$CLOUD_KEY:default:admin" \
  "$CLOUD_BIN" > "$LOGS_DIR/cloud.log" 2>&1 &
register cloud "$!" TERM
wait_health cloud "$CLOUD_PORT" "$!" || die "cloud did not come up."

# TOKENFUSE_MAX_RUN_BUDGET_USD (tokenfuse v1.5.0, invariant 73): the operator's
# ceiling on the budget one run may be granted. A run's budget comes from the
# header the AGENT sends (x-fuse-budget-usd), from a policy default or from the
# built-in USD 5, and the next call of an open run could widen it, so with no
# ceiling the per-run limit is whatever the caller says. Set on EVERY gateway
# start below, from RUN_BUDGET_CEILING_USD (default 5.00, or --run-budget-ceiling).
# @claude 2026-10-04: the default equals tokenfuse's own DEFAULT_RUN_BUDGET, so an
# ordinary run is unchanged and only a caller-declared larger budget is clamped.
# NOT the Cloud's budget: a budget that comes from the Cloud is the operator's own
# word and tokenfuse never clamps it. NOT the mcp-broker below: it holds no run
# budget. One figure per run, not per agent: an agent that opens a new run id gets
# a new ceiling's worth. scripts/run-budget-ceiling-is-set.sh holds the starts.
# The agent firewall rides the same starts as TOKENFUSE_FIREWALL, from FIREWALL_MODE
# (enforce by default; --firewall changes it, and resolve_firewall_mode refuses any
# other word). It is a plain setting, not a secret, so it sits with the other
# settings of each start. It is not on the mcp-broker below, which reads no firewall.
# scripts/firewall-is-enforce.sh holds the starts.
# The PII masks ride the same starts as TOKENFUSE_DLP_PII, from PII_MODE (shadow by
# default; --pii changes it, and resolve_pii_mode refuses any other word). The MCP
# broker start carries TOKENFUSE_MCP_DLP_PII from the same variable.
# scripts/pii-is-shadow.sh holds the starts.
log "starting gateway on :$GATEWAY_PORT (enforce, stub upstream, run budget ceiling $RUN_BUDGET_CEILING_USD USD, agent firewall $FIREWALL_MODE, reporting to the cloud)"
if [ -n "$WARDRYX_URL" ]; then
  # ${a[@]+"${a[@]}"} and not "${a[@]}": under `set -u` bash 3.2, which is what
  # /usr/bin/env bash resolves to on macOS, an empty array expansion is an
  # unbound-variable error. Written the short way this line breaks every run
  # that does NOT ask for delegation, which is all of them by default.
  #
  # TOKENFUSE_CACHE="off": unset, the gateway's semantic response cache
  # defaults to shadow mode, which takes one global mutex per call and walks
  # up to 10,000 cached entries computing cosine similarity, serving nothing.
  # tokenfuse#319.
  # TOKENFUSE_DECLASSIFY_KEY, TOKENFUSE_ADMIN_KEYS, TOKENFUSE_CLOUD_KEY,
  # TOKENFUSE_CLIENT_KEYS and TOKENFUSE_WARDRYX_KEY are prefix assignments BEFORE
  # `env`, not arguments to it: env would put the value on its own command line
  # for the moment before it execs the gateway, where `ps` can read it. A prefix
  # assignment lands in the environment of the process only.
  TOKENFUSE_CLOUD_KEY="$CLOUD_KEY" \
  TOKENFUSE_DECLASSIFY_KEY="$GATEWAY_DECLASSIFY_KEY" \
  TOKENFUSE_ADMIN_KEYS="$GATEWAY_ADMIN_KEY" \
  TOKENFUSE_CLIENT_KEYS="$GATEWAY_CLIENT_KEYS" \
  TOKENFUSE_WARDRYX_KEY="$WARDRYX_PEP_KEY" \
  env ${DELEG_ENV[@]+"${DELEG_ENV[@]}"} \
  TOKENFUSE_ADDR="127.0.0.1:$GATEWAY_PORT" \
  TOKENFUSE_MAX_RUN_BUDGET_USD="$RUN_BUDGET_CEILING_USD" \
  TOKENFUSE_FIREWALL="$FIREWALL_MODE" \
  TOKENFUSE_DLP_PII="$PII_MODE" \
  TOKENFUSE_ALLOW_STUB="1" \
  TOKENFUSE_MODE="enforce" \
  TOKENFUSE_IDENTITY_STRICT="enforce" \
  TOKENFUSE_CACHE="off" \
  TOKENFUSE_EVENTS_PATH="$EVENTS_FILE" \
  TOKENFUSE_DATA_DIR="$STACK_UP_HOME/traces/gateway" \
  TOKENFUSE_CLOUD_URL="http://127.0.0.1:$CLOUD_PORT" \
  TOKENFUSE_WARDRYX_MODE="enforce" \
  TOKENFUSE_WARDRYX_FAILMODE="closed" \
  TOKENFUSE_WARDRYX_URL="$WARDRYX_URL" \
  TOKENFUSE_WARDRYX_TIMEOUT_MS="2000" \
    "$GATEWAY_BIN" > "$LOGS_DIR/gateway.log" 2>&1 &
else
  # ${a[@]+"${a[@]}"} and not "${a[@]}": under `set -u` bash 3.2, which is what
  # /usr/bin/env bash resolves to on macOS, an empty array expansion is an
  # unbound-variable error. Written the short way this line breaks every run
  # that does NOT ask for delegation, which is all of them by default.
  #
  # TOKENFUSE_CACHE="off": unset, the gateway's semantic response cache
  # defaults to shadow mode, which takes one global mutex per call and walks
  # up to 10,000 cached entries computing cosine similarity, serving nothing.
  # tokenfuse#319.
  # TOKENFUSE_DECLASSIFY_KEY, TOKENFUSE_ADMIN_KEYS and TOKENFUSE_CLIENT_KEYS are
  # prefix assignments BEFORE `env`, not arguments to it, and so is TOKENFUSE_CLOUD_KEY:
  # env would put the value on its own command line for the moment before it execs
  # the gateway, where `ps` can read it. A prefix assignment lands in the environment
  # of the process only.
  TOKENFUSE_CLOUD_KEY="$CLOUD_KEY" \
  TOKENFUSE_DECLASSIFY_KEY="$GATEWAY_DECLASSIFY_KEY" \
  TOKENFUSE_ADMIN_KEYS="$GATEWAY_ADMIN_KEY" \
  TOKENFUSE_CLIENT_KEYS="$GATEWAY_CLIENT_KEYS" \
  env ${DELEG_ENV[@]+"${DELEG_ENV[@]}"} \
  TOKENFUSE_ADDR="127.0.0.1:$GATEWAY_PORT" \
  TOKENFUSE_MAX_RUN_BUDGET_USD="$RUN_BUDGET_CEILING_USD" \
  TOKENFUSE_FIREWALL="$FIREWALL_MODE" \
  TOKENFUSE_DLP_PII="$PII_MODE" \
  TOKENFUSE_ALLOW_STUB="1" \
  TOKENFUSE_MODE="enforce" \
  TOKENFUSE_IDENTITY_STRICT="enforce" \
  TOKENFUSE_CACHE="off" \
  TOKENFUSE_EVENTS_PATH="$EVENTS_FILE" \
  TOKENFUSE_DATA_DIR="$STACK_UP_HOME/traces/gateway" \
  TOKENFUSE_CLOUD_URL="http://127.0.0.1:$CLOUD_PORT" \
    "$GATEWAY_BIN" > "$LOGS_DIR/gateway.log" 2>&1 &
fi
register gateway "$!" INT
wait_health gateway "$GATEWAY_PORT" "$!" || die "gateway did not come up."

if [ "$NO_DEMO" -eq 0 ]; then
  if [ "$DEMO_FLEET" -eq 1 ]; then
    seed_demo_fleet
  else
    seed_demo
  fi
  # demo_traffic runs below, once the policy plane answers: see after wardryx.
fi

# --------------------------------------------------------------------------
# Dashboard (optional): build the static export once, serve it with python3.
# --------------------------------------------------------------------------

DASH_URL=""
DASH_LINK_FILE=""
if [ "$WANT_DASHBOARD" -eq 1 ]; then
  DASH_DIR="$TF_REPO/cloud/dashboard"
  DASH_OUT="$DASH_DIR/out"
  if [ -f "$DASH_OUT/index.html" ] \
     && ! stale_paths "$MARKERS_DIR/.marker-dashboard" "$DASH_DIR/app" "$DASH_DIR/next.config.mjs" "$DASH_DIR/package.json"; then
    log "dashboard: static build up to date, skipping"
  else
    log "dashboard: building the static export (npm; the first build downloads dependencies)"
    if ( cd "$DASH_DIR" && npm ci >/dev/null 2>&1 && npm run build >/dev/null 2>&1 ); then
      : > "$MARKERS_DIR/.marker-dashboard"
    else
      warn "dashboard build failed; continuing without it (API on :$CLOUD_PORT is up). See the note in README.md."
      WANT_DASHBOARD=0
    fi
  fi
fi
if [ "$WANT_DASHBOARD" -eq 1 ] && [ -f "$DASH_OUT/index.html" ]; then
  log "serving dashboard on :$DASH_PORT"
  python3 -m http.server "$DASH_PORT" --bind 127.0.0.1 --directory "$DASH_OUT" > "$LOGS_DIR/dashboard.log" 2>&1 &
  register dashboard "$!" TERM
  if wait_health dashboard "$DASH_PORT" "$!" / 20; then
    DASH_URL="http://127.0.0.1:$DASH_PORT/?base=http://127.0.0.1:$CLOUD_PORT"
    # The link with the key goes after #key=. A browser never sends a fragment to
    # a server, so the key stays out of the dashboard's access log and the Referer
    # (tokenfuse#469). It is written to a 0600 file and not printed (invariant 26).
    DASH_LINK_FILE="$STACK_UP_HOME/dashboard-link"
    rm -f "$DASH_LINK_FILE"
    if ! ( umask 077; printf '%s\n' "$DASH_URL#key=$CLOUD_KEY" > "$DASH_LINK_FILE" ) \
       || ! chmod 600 "$DASH_LINK_FILE"; then
      warn "could not write $DASH_LINK_FILE; the dashboard runs, but its key-bearing link is not written. The key is in $CLOUD_KEY_FILE."
      DASH_LINK_FILE=""
    fi
  fi
fi

# --------------------------------------------------------------------------
# Keyryx: key custody, and the witness of the record (invariant 30, and invariant 23
# for the keys' custody and their separation).
# --------------------------------------------------------------------------
# Custody holds the keys: wardryx's approval key (wardryx v2.2.0 with
# WARDRYX_APPROVAL_SIGNER=keyryx, keyryx's wardryx-approval key) and trailryx-root,
# the ES384 key each sealed record's root is signed under. The witness reads the
# record and the event streams from a process of its own and holds nothing that
# custody signs with. Custody and the witness keep separate data directories and
# separate root keys. The root keys and the record-seal credential are minted once
# and kept, so a root signed in one run still verifies in the next. No key value
# goes to the terminal, a log or an argv.
#
# It starts when WANT_KEYRYX says so: by default, with the policy plane or the record
# plane, and never under --without-keyryx. wardryx cannot sign without custody, so a
# custody that does not come up stops a run with the policy plane. Without it, the
# run goes on and says the record is not signed this run.
KEYRYX_SIGNING=0
if [ "$WANT_KEYRYX" -eq 1 ]; then
  port_busy "$KEYRYX_PORT" && die "port $KEYRYX_PORT is busy; keyryx custody cannot listen there."
  port_busy "$KEYRYX_WITNESS_PORT" && die "port $KEYRYX_WITNESS_PORT is busy; the keyryx witness cannot listen there."
  # Kept across runs (invariant 30): the custody and witness directories are not wiped,
  # because the keys in them, and the root keys that wrap them, must outlive this run for
  # a sealed root to verify in the next one. A directory an earlier run made is reused.
  mkdir -p "$KEYRYX_CUSTODY_DIR" "$KEYRYX_WITNESS_DIR" "$KEYRYX_ALERTS_DIR" \
    || die "could not create the keyryx state under $KEYRYX_DIR."
  chmod 700 "$KEYRYX_CUSTODY_DIR" "$KEYRYX_WITNESS_DIR" "$KEYRYX_ALERTS_DIR" \
    || die "could not make the keyryx data directories 0700."

  # The two root keys and the record-seal credential are minted ONCE: an existing
  # non-empty file is read and kept, and only a missing one is minted (invariant 30).
  # Each mint is refused when empty, above the first custody start: the root key file
  # is read at start, and an empty value would start a custody that wraps its keys
  # under nothing.
  if [ -s "$KEYRYX_CUSTODY_ROOT_KEY_PATH" ]; then
    KEYRYX_CUSTODY_ROOT_KEY="$(cat "$KEYRYX_CUSTODY_ROOT_KEY_PATH")"
  else
    KEYRYX_CUSTODY_ROOT_KEY="$(rand_hex 32)"
    [ -n "$KEYRYX_CUSTODY_ROOT_KEY" ] \
      || die "could not mint keyryx's custody root key (no openssl, and /dev/urandom gave nothing); refusing to start custody without one."
  fi
  if [ -s "$KEYRYX_WITNESS_ROOT_KEY_PATH" ]; then
    KEYRYX_WITNESS_ROOT_KEY="$(cat "$KEYRYX_WITNESS_ROOT_KEY_PATH")"
  else
    KEYRYX_WITNESS_ROOT_KEY="$(rand_hex 32)"
    [ -n "$KEYRYX_WITNESS_ROOT_KEY" ] \
      || die "could not mint keyryx's witness root key (no openssl, and /dev/urandom gave nothing); refusing to start the witness without one."
  fi
  if [ -s "$KEYRYX_TRAILRYX_KEY_PATH" ]; then
    KEYRYX_TRAILRYX_KEY="$(cat "$KEYRYX_TRAILRYX_KEY_PATH")"
  else
    KEYRYX_TRAILRYX_KEY="$(rand_hex 24)"
    [ -n "$KEYRYX_TRAILRYX_KEY" ] \
      || die "could not mint the credential the record seal presents to keyryx (no openssl, and /dev/urandom gave nothing); refusing to start custody that would admit nobody to sign a root."
  fi
  # The wardryx key is minted for this run, as before: it is a bearer that wardryx is
  # handed at its own start, and the policy below names its digest.
  KEYRYX_WARDRYX_KEY="$(rand_hex 24)"
  [ -n "$KEYRYX_WARDRYX_KEY" ] \
    || die "could not mint the key wardryx presents to keyryx (no openssl, and /dev/urandom gave nothing); refusing to start custody that would admit nobody."

  # The key files are written under umask 077 and made 0600. A key that is already on
  # disk is not rewritten. The bearer keys are written with no trailing newline, so the
  # bytes presented are exactly the bytes the policy's digest was taken from.
  if ! ( umask 077
         [ -s "$KEYRYX_CUSTODY_ROOT_KEY_PATH" ] || printf '%s\n' "$KEYRYX_CUSTODY_ROOT_KEY" > "$KEYRYX_CUSTODY_ROOT_KEY_PATH" || exit 1
         [ -s "$KEYRYX_WITNESS_ROOT_KEY_PATH" ] || printf '%s\n' "$KEYRYX_WITNESS_ROOT_KEY" > "$KEYRYX_WITNESS_ROOT_KEY_PATH" || exit 1
         [ -s "$KEYRYX_TRAILRYX_KEY_PATH" ] || printf '%s' "$KEYRYX_TRAILRYX_KEY" > "$KEYRYX_TRAILRYX_KEY_PATH" || exit 1
         printf '%s' "$KEYRYX_WARDRYX_KEY" > "$KEYRYX_WARDRYX_KEY_PATH" ); then
    die "could not write keyryx's key files under $KEYRYX_DIR; refusing to start custody whose keys nobody could read."
  fi
  chmod 600 "$KEYRYX_CUSTODY_ROOT_KEY_PATH" || die "could not make $KEYRYX_CUSTODY_ROOT_KEY_PATH 0600."
  chmod 600 "$KEYRYX_WITNESS_ROOT_KEY_PATH" || die "could not make $KEYRYX_WITNESS_ROOT_KEY_PATH 0600."
  chmod 600 "$KEYRYX_TRAILRYX_KEY_PATH" || die "could not make $KEYRYX_TRAILRYX_KEY_PATH 0600."
  chmod 600 "$KEYRYX_WARDRYX_KEY_PATH" || die "could not make $KEYRYX_WARDRYX_KEY_PATH 0600."
  # The record plane's directory exists before the witness reads it.
  mkdir -p "$RECORDS_DIR" || warn "could not create $RECORDS_DIR; the witness will find no record to read until it exists."
  # The record-seal digest: the policy names the credential by the SHA-256 of its bytes.
  KEYRYX_TRAILRYX_DIGEST="$(file_sha "$KEYRYX_TRAILRYX_KEY_PATH")"
  [ -n "$KEYRYX_TRAILRYX_DIGEST" ] \
    || die "could not hash the record-seal credential; refusing to write a custody policy that names nobody."

  # The policy names two consumers, each by the digest of its bearer key, and the keys
  # each may sign with: wardryx with wardryx-approval, and the record seal with
  # trailryx-root, an ES384 key (the one trailryx's signer reads). The digests are
  # public; the keys stay in their files.
  KEYRYX_WARDRYX_DIGEST="$(file_sha "$KEYRYX_WARDRYX_KEY_PATH")"
  [ -n "$KEYRYX_WARDRYX_DIGEST" ] \
    || die "could not hash wardryx's keyryx key; refusing to write a custody policy that names nobody."
  cat > "$KEYRYX_POLICY_PATH" <<JSON
{"version": 1,
 "keys": [{"name": "wardryx-approval", "alg": "ES256"}, {"name": "trailryx-root", "alg": "ES384"}],
 "consumers": [{"name": "wardryx", "auth": {"key_digest": "sha256:$KEYRYX_WARDRYX_DIGEST"},
                "grants": {"wardryx-approval": ["sign"]}},
               {"name": "record-seal", "auth": {"key_digest": "sha256:$KEYRYX_TRAILRYX_DIGEST"},
                "grants": {"trailryx-root": ["sign"]}}]}
JSON

  log "starting keyryx custody on :$KEYRYX_PORT (wardryx's approval key)"
  KEYRYX_ADDR="127.0.0.1:$KEYRYX_PORT" \
  KEYRYX_DATA="$KEYRYX_CUSTODY_DIR" \
  KEYRYX_ROOT_KEY_FILE="$KEYRYX_CUSTODY_ROOT_KEY_PATH" \
  KEYRYX_POLICY="$KEYRYX_POLICY_PATH" \
  KEYRYX_EVENTS="$KEYRYX_CUSTODY_EVENTS" \
    "$KEYRYX_BIN" custody > "$LOGS_DIR/keyryx.log" 2>&1 &
  register keyryx "$!" TERM
  # wardryx signs grants through custody and fails a grant it cannot sign (503,
  # the hold stays pending), so a custody that does not answer stops a run that has
  # the policy plane. A run without it goes on, and its record is not signed this run.
  CUSTODY_UP=0
  if wait_health keyryx "$KEYRYX_PORT" "$!"; then
    CUSTODY_UP=1
  elif [ "$WANT_POLICY" -eq 1 ]; then
    die "keyryx custody did not come up; wardryx cannot sign approvals without it, so the stand stops. See $LOGS_DIR/keyryx.log."
  else
    warn "keyryx custody did not come up, so this run's record is NOT signed. See $LOGS_DIR/keyryx.log."
  fi
  # The record seal is pinned to custody's active trailryx-root key before anything is signed
  # under it (invariant 31). A refused pin leaves this run's record unsigned, with the reason.
  if [ "$CUSTODY_UP" -eq 1 ]; then
    if record_key_pin; then
      KEYRYX_SIGNING=1
    else
      warn "record seal: $KEYRYX_RECORD_KID_WHY; this run's record is not signed."
    fi
  fi

  # The witness reads the streams, the record and the public key routes of custody, and
  # writes none of them: its findings go to their own file, off the bus it witnesses,
  # which heraldyx reads (invariant 32). It reads the seal's records directory under the
  # tenant the seal writes (invariant 30).
  log "starting the keyryx witness on :$KEYRYX_WITNESS_PORT (reads the event streams and the record, writes none of them)"
  KEYRYX_WITNESS_ADDR="127.0.0.1:$KEYRYX_WITNESS_PORT" \
  KEYRYX_WITNESS_DATA="$KEYRYX_WITNESS_DIR" \
  KEYRYX_WITNESS_ROOT_KEY_FILE="$KEYRYX_WITNESS_ROOT_KEY_PATH" \
  KEYRYX_WITNESS_EVENTS="$EVENTS_DIR" \
  KEYRYX_WITNESS_RECORDS="$RECORDS_TENANT|$RECORDS_DIR" \
  KEYRYX_WITNESS_CUSTODY_URL="http://127.0.0.1:$KEYRYX_PORT" \
  KEYRYX_WITNESS_ALERTS="$KEYRYX_ALERTS_FILE" \
    "$KEYRYX_BIN" witness > "$LOGS_DIR/keyryx-witness.log" 2>&1 &
  register keyryx-witness "$!" TERM
  # The witness is optional, unlike custody: the record is still sealed without it,
  # and this says so, rather than stopping a stand that wardryx can use.
  wait_health keyryx-witness "$KEYRYX_WITNESS_PORT" "$!" \
    || warn "keyryx witness did not come up; this run's record is not witnessed. See $LOGS_DIR/keyryx-witness.log."
fi

# The record plane's signing state, for the scheduled seal. routines.sh reads it, because
# a timer inherits no environment (invariant 30). "on" only when custody came up this run.
if [ "$KEYRYX_SIGNING" -eq 1 ]; then SIGNING_STATE=on; else SIGNING_STATE=off; fi
if ! mkdir -p "$KEYRYX_DIR" || ! printf '%s\n' "$SIGNING_STATE" > "$KEYRYX_DIR/record-signing"; then
  warn "could not write $KEYRYX_DIR/record-signing; the scheduled seal will not sign its records."
fi

# --------------------------------------------------------------------------
# Wardryx (optional): policy decision point with the seeded demo policy.
# --------------------------------------------------------------------------

if [ "$WANT_POLICY" -eq 1 ]; then
  WARDRYX_REPO="$(pinned_repo wardryx Wardryx)" || die "could not fetch wardryx, and the gateway started above is already wired to it; refusing to run it without its policy plane."
fi
if [ "$WANT_POLICY" -eq 1 ]; then
  migrate_legacy wardryx
  WARDRYX_BIN="$BIN_DIR/wardryx"
  if foreign_binary wardryx; then
    log "wardryx: already installed by another tool; using $WARDRYX_BIN"
  elif installed_by_us wardryx && ! stale_paths "$MARKERS_DIR/.marker-wardryx" "$WARDRYX_REPO/cmd" "$WARDRYX_REPO/internal" "$WARDRYX_REPO/go.mod"; then
    log "wardryx: up to date, skipping build"
  else
    log "wardryx: building (Go)"
    if ! ( cd "$WARDRYX_REPO" && go build -o "$BUILD_DIR/wardryx" ./cmd/wardryx ) \
       || ! install_binary wardryx "$BUILD_DIR/wardryx"; then
      die "wardryx build failed, and the gateway started above is already wired to it; refusing to run it without its policy plane. See the build output above."
    else
      : > "$MARKERS_DIR/.marker-wardryx"
    fi
  fi
fi
if [ "$WANT_POLICY" -eq 1 ]; then
  # wardryx before v2.2.0 does not read WARDRYX_APPROVAL_SIGNER and would sign its
  # approvals with a secret this run no longer sets, so it is refused here rather
  # than started. scripts/keyryx-is-per-run.sh holds this check.
  bin_reads_setting "$WARDRYX_BIN" WARDRYX_APPROVAL_SIGNER \
    || die "$WARDRYX_BIN predates wardryx v2.2.0 and does not read WARDRYX_APPROVAL_SIGNER, so its approvals would not be signed by keyryx. Update the wardryx checkout ($WARDRYX_REPO) and run again with --force-install if another tool installed it."
  log "starting wardryx on :$WARDRYX_PORT (demo policy)"
  # The allow-list rehearsal rule for the mockryx drill: the one agent the drill
  # rehearses may call only lookup_order_status (@decided 2026-10-13). allow_tool is
  # wardryx v1.3.0 and later. An older wardryx refuses the whole file at start ("field
  # allow_tool not found"), and wardryx then does not come up, which stops this run
  # (the gateway is wired to it and would refuse every decision). So the rule is
  # appended only when the binary that will run names allow_tool.
  # Otherwise the rest of the demo policy starts, and this says why.
  if bin_reads_setting "$WARDRYX_BIN" allow_tool; then
    cat >> "$POLICY_FILE" <<'YAML'
- name: mockryx-allow-list
  target: "agent://mockryx.local/allow-list-rehearsal"
  allow_tool:
    - lookup_order_status
YAML
  else
    warn "$WARDRYX_BIN predates wardryx v1.3.0 and does not read allow_tool, so the mockryx-allow-list rehearsal rule is not seeded. Update the wardryx checkout ($WARDRYX_REPO) so the next run rebuilds it."
  fi
  # The typed risk hold (--typed-risk-signal, invariant 28). A brokered tool call that
  # the signal never reaches is held for a person instead of allowed for want of one:
  # a producer outage, a spent budget or a call padded past the arguments cap each
  # left a hold_if_signal rule nothing to read. Seeded only under the flag, and only
  # when the wardryx that will run names when_absent (wardryx v1.4.0 and later). The
  # target is every agent: a brokered call carries the broker's caller id, which is
  # not one trust domain. Single-use stays on (WARDRYX_APPROVAL_SINGLE_USE is not
  # set here), so one approval lifts one held call.
  if [ "$TYPED_RISK_SIGNAL" -eq 1 ]; then
    bin_reads_setting "$WARDRYX_BIN" when_absent \
      || die "--typed-risk-signal needs wardryx v1.4.0 or newer, for the hold on a missing signal, and $WARDRYX_BIN does not read when_absent. Update the wardryx checkout ($WARDRYX_REPO) and run again with --force-install if another tool installed it."
    cat >> "$POLICY_FILE" <<'YAML'
- name: stack-up-typed-risk-hold
  target: "agent://*"
  hold_if_signal:
    name: action.risk_class
    values: [destructive, external_send, financial]
    min_probability: 0.8
    when_absent: hold
YAML
    log "typed: wardryx holds a brokered call that the risk signal does not reach (stack-up-typed-risk-hold, when_absent: hold); an approval lifts one call"
    # The tool hold (invariant 34). stack-single and stack-k8s hold a tool call nothing
    # grants on a default install; here it goes with this flag, because this is the one run
    # whose broker asks wardryx at all. Without it no tool call reaches a policy decision
    # point, so a floor would be a rule nothing reads. Only a grant lifts it: the demo rules
    # above restrict and grant nothing. grant-drills is the two stacks' rule for the fire-drill
    # identities, and grant-broker-demo keeps the example this run prints working: one tool,
    # one id, on the broker's static key. Refused before wardryx starts, because a wardryx
    # older than v2.6.0 refuses the file at load and the stand would stop with no reason.
    bin_reads_setting "$WARDRYX_BIN" when_no_grant \
      || die "--typed-risk-signal needs wardryx v2.6.0 or newer, for the tool hold, and $WARDRYX_BIN does not read when_no_grant. Update the wardryx checkout ($WARDRYX_REPO) and run again with --force-install if another tool installed it."
    cat >> "$POLICY_FILE" <<YAML
# tool-hold: begin (managed by up.sh; --typed-risk-signal, invariant 34)
- name: tool-hold
  target: "*"
  when_no_grant: hold
- name: grant-drills
  target: agent://mockryx.local/*
  grant_tool: ["*"]
- name: grant-broker-demo
  target: agent://$DEMO_TRUST_DOMAIN/mcp-broker-demo
  grant_tool: [ask]
  require_identity_source: [client-key]
  deny_if_chain_unproven: true
# tool-hold: end
YAML
    log "typed: wardryx holds a brokered tool call nothing grants (tool-hold, when_no_grant: hold); model calls pass"
  fi
  # WARDRYX_KEYS names this run's two keys in wardryx's own "key:org:role" form.
  # The gateway, the MCP broker and scopyx are enforcement points and hold the pep
  # key; the admin key is the operator's. With real keys set, wardryx answers no
  # devkey (WARDRYX_ALLOW_DEVKEY is not set here, and the variable is not used).
  WARDRYX_KEYS="$WARDRYX_PEP_KEY:default:pep,$WARDRYX_ADMIN_KEY:default:admin" \
  WARDRYX_APPROVAL_SIGNER=keyryx \
  WARDRYX_KEYRYX_URL="http://127.0.0.1:$KEYRYX_PORT" \
  WARDRYX_KEYRYX_CREDENTIAL_FILE="$KEYRYX_WARDRYX_KEY_PATH" \
  WARDRYX_POLICY_ARCHIVE="$EVENTS_DIR/wardryx-policy-archive" \
    "$WARDRYX_BIN" serve -addr "127.0.0.1:$WARDRYX_PORT" -events "$EVENTS_DIR/wardryx.ndjson" -policy "$POLICY_FILE" \
    > "$LOGS_DIR/wardryx.log" 2>&1 &
  register wardryx "$!" TERM
  # The gateway above is wired to this PDP and fails closed on it, so a wardryx
  # that does not answer stops the stand here; the EXIT trap stops what started.
  wait_health wardryx "$WARDRYX_PORT" "$!" || die "wardryx did not come up; the gateway refuses every decision without it (TOKENFUSE_WARDRYX_FAILMODE=closed), so the stand stops. See $LOGS_DIR/wardryx.log."
fi

# The demo's calls through the gateway, after every plane that answers them and
# before the planes that read what they leave. The gateway fails closed on
# wardryx (TOKENFUSE_WARDRYX_FAILMODE=closed), so a call made before wardryx
# listens is refused for want of a decision, not by the Breaker: measured on a
# Linux bring-up 2026-10-19, all six refused that way. After the seed, because the
# seed fills the dashboard and this fills the event bus, and idryx, the notifier
# and the record plane below read the bus. Both are part of the demonstration, so
# both are skipped by --no-demo together: a run that asked for no demo data must
# not get demo traffic through the back door. scripts/demo-runs-after-its-planes.sh
# holds the order.
if [ "$NO_DEMO" -eq 0 ]; then
  demo_traffic
fi

# --------------------------------------------------------------------------
# Idryx (optional): identity/access graph, loaded from the event stream.
# --------------------------------------------------------------------------

if [ "$WANT_IDENTITY" -eq 1 ]; then
  IDRYX_REPO="$(pinned_repo idryx Idryx)" || { warn "could not fetch idryx; skipping."; WANT_IDENTITY=0; }
fi
if [ "$WANT_IDENTITY" -eq 1 ]; then
  migrate_legacy idryx
  IDRYX_BIN="$BIN_DIR/idryx"
  if foreign_binary idryx; then
    log "idryx: already installed by another tool; using $IDRYX_BIN"
  elif installed_by_us idryx && ! stale_paths "$MARKERS_DIR/.marker-idryx" "$IDRYX_REPO/cmd" "$IDRYX_REPO/internal" "$IDRYX_REPO/go.mod"; then
    log "idryx: up to date, skipping build"
  else
    log "idryx: building (Go)"
    if ! ( cd "$IDRYX_REPO" && go build -o "$BUILD_DIR/idryx" ./cmd/idryx ) \
       || ! install_binary idryx "$BUILD_DIR/idryx"; then
      warn "idryx build failed; skipping."; WANT_IDENTITY=0
    else
      : > "$MARKERS_DIR/.marker-idryx"
    fi
  fi
fi
if [ "$WANT_IDENTITY" -eq 1 ]; then
  log "starting idryx on :$IDRYX_PORT"
  "$IDRYX_BIN" serve --addr "127.0.0.1:$IDRYX_PORT" --load "tokenfuse:$EVENTS_FILE" \
    > "$LOGS_DIR/idryx.log" 2>&1 &
  register idryx "$!" TERM
  wait_health idryx "$IDRYX_PORT" "$!" || warn "idryx did not come up. Continuing."
fi

# --------------------------------------------------------------------------
# The notifier (optional): reads the shared event log, writes what it would
# mail.
#
# It is a server in shape (it runs until stopped) but it listens on nothing, so
# there is no port to reserve, none to collide with, and no health endpoint to
# wait on: it is up when its process is alive, and the honest check for that is
# the process table entry `register` already keeps.
#
# HERALDYX_MAIL_FILE, always, on this launcher. Its own default is to send
# nothing at all, and given an SMTP host it would send for real, but this is the
# script a stranger runs on their laptop to look at the stack for ten minutes.
# So the mail path is pinned to a file: everything downstream of "should this
# person be told" runs exactly as it does on a real box, and the last step
# writes to disk instead of to somebody's colleagues.
# --------------------------------------------------------------------------

if [ "$WANT_NOTIFY" -eq 1 ]; then
  HERALDYX_REPO="$(pinned_repo heraldyx Heraldyx)" || { warn "could not fetch heraldyx; skipping."; WANT_NOTIFY=0; }
fi
if [ "$WANT_NOTIFY" -eq 1 ]; then
  migrate_legacy heraldyx
  HERALDYX_BIN="$BIN_DIR/heraldyx"
  if foreign_binary heraldyx; then
    log "heraldyx: already installed by another tool; using $HERALDYX_BIN"
  elif installed_by_us heraldyx && ! stale_paths "$MARKERS_DIR/.marker-heraldyx" "$HERALDYX_REPO/cmd" "$HERALDYX_REPO/internal" "$HERALDYX_REPO/go.mod"; then
    log "heraldyx: up to date, skipping build"
  else
    log "heraldyx: building (Go)"
    if ! ( cd "$HERALDYX_REPO" && go build -o "$BUILD_DIR/heraldyx" ./cmd/heraldyx ) \
       || ! install_binary heraldyx "$BUILD_DIR/heraldyx"; then
      warn "heraldyx build failed; skipping."; WANT_NOTIFY=0
    else
      : > "$MARKERS_DIR/.marker-heraldyx"
    fi
  fi
fi
if [ "$WANT_NOTIFY" -eq 1 ]; then
  MAIL_FILE="$STACK_UP_HOME/mail.txt"
  log "starting heraldyx (writes what it would mail to $MAIL_FILE)"
  # --from-now=false so the demo dataset seeded moments ago is what it reads.
  # On a real box the opposite is right, and is the default there: nobody wants
  # a month of history mailed at once. Here the history IS the demonstration,
  # and it is four minutes old.
  #
  # HERALDYX_MIN_SEVERITY below is "medium", not stack-single's and
  # stack-k8s's "high": deliberately different, and previously unstated
  # anywhere. This is the sandbox meant to show a newcomer what an alert
  # looks like within a few minutes of ./up.sh, so a lower threshold gives
  # the short demo something to show; stack-single and stack-k8s are real
  # deployments, where "high" keeps a real operator's inbox quiet until
  # something serious happens. Same variable, opposite correct default, for
  # two genuinely different audiences.
  # The bus, and the keyryx witness's findings, which are not on the bus (invariant 32).
  # A file that is not there yet (no witness this run) is skipped and looked for again.
  HERALDYX_EVENTS="$EVENTS_DIR,$KEYRYX_ALERTS_FILE" \
  HERALDYX_TO="you@example.com" \
  HERALDYX_MAIL_FILE="$MAIL_FILE" \
  HERALDYX_STATE="$STACK_UP_HOME/heraldyx-state.json" \
  HERALDYX_MIN_SEVERITY="medium" \
  HERALDYX_BOX="stack-up" \
    "$HERALDYX_BIN" --from-now=false \
    > "$LOGS_DIR/heraldyx.log" 2>&1 &
  register heraldyx "$!" TERM
fi

# --------------------------------------------------------------------------
# The web-egress enforcement point.
#
# The one plane here that governs what agents do to the OUTSIDE rather than to
# each other. Everything the box already does, budget, policy, identity, is
# about the operator's own services; this is about the internet, which is where
# an agent leaks a customer list or reads a page that tells it what to do next.
#
# It binds loopback like everything else, and it is a thing agents CALL rather
# than a thing that watches, so nothing leaves this machine unless something
# asks it to. The demonstration below deliberately asks for something that is
# refused before any packet leaves, so the sandbox shows the product working
# without reaching the network at all.
# --------------------------------------------------------------------------

if [ "$WANT_EGRESS" -eq 1 ]; then
  SCOPYX_REPO="$(pinned_repo scopyx Scopyx)" || { warn "could not fetch scopyx; skipping."; WANT_EGRESS=0; }
fi
if [ "$WANT_EGRESS" -eq 1 ]; then
  migrate_legacy scopyx
  SCOPYX_BIN="$BIN_DIR/scopyx"
  if foreign_binary scopyx; then
    log "scopyx: already installed by another tool; using $SCOPYX_BIN"
  elif installed_by_us scopyx && ! stale_paths "$MARKERS_DIR/.marker-scopyx" "$SCOPYX_REPO/cmd" "$SCOPYX_REPO/internal" "$SCOPYX_REPO/go.mod"; then
    log "scopyx: up to date, skipping build"
  else
    log "scopyx: building (Go)"
    if ! ( cd "$SCOPYX_REPO" && go build -o "$BUILD_DIR/scopyx" ./cmd/scopyx ) \
       || ! install_binary scopyx "$BUILD_DIR/scopyx"; then
      warn "scopyx build failed; skipping."; WANT_EGRESS=0
    else
      : > "$MARKERS_DIR/.marker-scopyx"
    fi
  fi
fi
if [ "$WANT_EGRESS" -eq 1 ]; then
  # Generated per run rather than fixed in this file. A credential committed to
  # a public repository is not a credential, and this one is also the agent's
  # IDENTITY: scopyx derives who is asking from which key was presented,
  # because that is the only authenticated fact it has.
  #
  # `local.invalid` on purpose: RFC 2606 reserves `.invalid`, so a sandbox
  # identity cannot collide with a real trust domain or be mistaken for one in
  # a trail somebody keeps.
  SCOPYX_SECRET="$( set +o pipefail; LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 40 )"
  SCOPYX_AGENT="agent://local.invalid/demo-agent"

  log "starting scopyx on 127.0.0.1:$SCOPYX_PORT (governed web egress)"
  # Its own FILE in the shared directory, never another plane's file. There is
  # no volume boundary on this launcher, so the separation is by filename, and
  # heraldyx reads the directory rather than any one file, which is why the
  # alert below arrives at all.
  # SCOPYX_WARDRYX_KEY is this run's enforcement-point key, WARDRYX_PEP_KEY, the
  # one the gateway and the MCP broker present to wardryx too. scopyx asks wardryx
  # for every egress decision, and wardryx answers a key only in the role WARDRYX_KEYS
  # gives it, which is pep. A variable rather than a literal, so the value is minted
  # for this run and never sits in this file.
  #
  # EVERY COMMENT ABOUT THIS BLOCK LIVES ABOVE IT, and that is not style. A
  # comment after a `\` ENDS the line continuation, so the assignments before it
  # stop being a command prefix and become ordinary shell variables that the
  # process never sees. Written the other way, scopyx would have started with no
  # SCOPYX_WARDRYX at all and refused to run, and `bash -n` would have been
  # perfectly happy: it is valid shell, it just does something else. shellcheck
  # caught it as SC2034, "appears unused", which is exactly what it looks like.
  SCOPYX_ADDR="127.0.0.1:$SCOPYX_PORT" \
  SCOPYX_KEYS="$SCOPYX_SECRET=$SCOPYX_AGENT" \
  SCOPYX_WARDRYX="http://127.0.0.1:$WARDRYX_PORT" \
  SCOPYX_WARDRYX_KEY="$WARDRYX_PEP_KEY" \
  SCOPYX_EVENTS="$EVENTS_DIR/scopyx.ndjson" \
  SCOPYX_MAX_FETCHES_PER_HOUR=50 \
    "$SCOPYX_BIN" > "$LOGS_DIR/scopyx.log" 2>&1 &
  register scopyx "$!" TERM

  # One governed call, so the sandbox SHOWS the thing rather than describing it.
  #
  # The destination is the cloud metadata endpoint, and it is chosen because it
  # is refused on its ADDRESS, before a single packet leaves this machine. A
  # demonstration that reached the real internet would be a demonstration with a
  # side effect, and this one has none: no DNS, no socket, no bytes.
  #
  # It is also the most useful refusal to show. An agent that can be talked into
  # fetching 169.254.169.254 reads the cloud credentials of whatever it runs on,
  # and no policy language contemplates that address, which is why it is refused
  # by the address rules and not by policy.
  ( for _ in 1 2 3 4 5 6 7 8 9 10; do
      curl -fsS -m 2 -o /dev/null -X POST "http://127.0.0.1:$SCOPYX_PORT" \
        -H "X-Scopyx-Key: $SCOPYX_SECRET" \
        -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fetch_url","arguments":{"url":"http://169.254.169.254/latest/meta-data/"}}}' \
        2>/dev/null && break
      sleep 0.5
    done ) >/dev/null 2>&1 || true
fi


# --------------------------------------------------------------------------
# CostCrew (optional, --with-finops): the FinOps console.
#
# An estate APP rather than a plane: it is a guest producer of the bus and
# calls nobody. The worst a bad line from it can do is be refused, and both
# consumers refuse lines by design and count them.
#
# THE TWO WIRINGS THAT MATTER, and both are one flag each.
#
# `-stack-events` names the file, and the NAME is the integration: genaryx
# tails a directory and keys each source's read offset off the file stem, so a
# stream under any other name is one it never reads. Empty is the default and
# means the whole integration is off, which is why a console started without it
# looks healthy and puts nothing anywhere.
#
# `-stack-passports` and `-stack-owner` are a PAIR, and the console refuses to
# start with one and not the other: "a passport with no owner is not a valid
# document; set the owner". Found by running it rather than by reading, and it
# is the console being right: idryx enriches an identity with the owner who
# answers for it, and a passport that names nobody enriches nothing. The owner
# here is this launcher, which is the honest answer in a sandbox, since it is
# what actually stood the agents up.
#
# `-stack-host` is the agent:// authority, and giving it $DEMO_TRUST_DOMAIN is
# the point rather than tidiness. The record plane accepts an event only if its
# agent id begins `agent://<domain>/`, matched against exactly one value, so a
# console minting under its own default would have every line it emits refused
# by the seal and counted as foreign. Same variable the seal is given, one
# source, and invariant 7 holds the pair.
if [ "$WITH_FINOPS" -eq 1 ]; then
  COSTCREW_REPO="$(pinned_repo costcrew)" || { warn "could not fetch costcrew; skipping finops."; WITH_FINOPS=0; }
fi
if [ "$WITH_FINOPS" -eq 1 ]; then
  migrate_legacy costcrew
  COSTCREW_BIN="$BIN_DIR/costcrew"
  if foreign_binary costcrew; then
    log "costcrew: already installed by another tool; using $COSTCREW_BIN"
  elif installed_by_us costcrew && ! stale_paths "$MARKERS_DIR/.marker-costcrew" "$COSTCREW_REPO/cmd" "$COSTCREW_REPO/internal" "$COSTCREW_REPO/go.mod"; then
    log "costcrew: up to date, skipping build"
  else
    log "costcrew: building (Go)"
    if ! ( cd "$COSTCREW_REPO" && go build -o "$BUILD_DIR/costcrew" ./cmd/costcrew ) \
       || ! install_binary costcrew "$BUILD_DIR/costcrew"; then
      warn "costcrew build failed; skipping finops."; WITH_FINOPS=0
    else
      : > "$MARKERS_DIR/.marker-costcrew"
    fi
  fi
fi
if [ "$WITH_FINOPS" -eq 1 ]; then
  COSTCREW_DIR="$STACK_UP_HOME/costcrew"
  mkdir -p "$COSTCREW_DIR"
  log "starting costcrew on :$COSTCREW_PORT (bus: costcrew.ndjson, agents under $DEMO_TRUST_DOMAIN)"
  "$COSTCREW_BIN" \
    -addr "127.0.0.1:$COSTCREW_PORT" \
    -data "$COSTCREW_DIR" \
    -stack-events "$EVENTS_DIR/costcrew.ndjson" \
    -stack-passports "$COSTCREW_DIR/passports" \
    -stack-owner "stack-up" \
    -stack-host "$DEMO_TRUST_DOMAIN" \
    > "$LOGS_DIR/costcrew.log" 2>&1 &
  register costcrew "$!" TERM
  # /healthz and not the board: every other route redirects to /login, and a
  # probe that followed that redirect would report a login page as health.
  wait_health costcrew "$COSTCREW_PORT" "$!" "/healthz" || \
    warn "costcrew did not come up; the rest of the stack is unaffected."
fi

# --------------------------------------------------------------------------
# typryx (optional, --with-typed): typed answers with a probability.
#
# An OPTIONAL add-on, the same shape as the two profiles above: without the
# flag this launcher behaves exactly as before it existed. What it adds is a
# small service that turns a yes/no or which-one question into a `choice`,
# `score`, or `noul` answer with a probability for every option, instead of a
# sentence a policy cannot threshold.
#
# HOW THE BINARY IS OBTAINED. Same as vouchryx and scopyx above: the pinned release
# is cloned (`pinned_repo`, invariant 29), and the binary is built from source with
# `go build`, never pulled as a
# container image. This launcher builds every plane from source and runs no
# containers (CLAUDE.md invariant 1's neighbourhood); the published
# `ghcr.io/taipanbox/typryx` image is for stack-single and stack-k8s, which
# already run everything else as containers.
#
# THE KEY, handled exactly as scopyx's is just above: a random bearer secret,
# generated fresh on every run, held only in this process's environment and
# never written to a file. It is printed once in the closing summary so an
# operator or an MCP client config for THIS run can use it; a restart mints a
# new one, the same "same generation, same 'empty refuses to start' stance" as
# scopyx, and unlike vouchryx's revoke key there is nothing here that needs to
# survive a restart.
#
# THE BACKEND is `stub` unless the operator chose a data mode (--typed-mode,
# resolved near the top of this file: jev or own-model) or exported a backend
# of their own: stub is free, deterministic, and makes no outbound call. This
# launcher never picks a paid or external backend for anyone; a run reaches Jev
# only when the operator typed `--typed-mode jev` and named a key FILE.
#
# THE JOURNAL is on the shared event bus now, `$EVENTS_DIR/typryx.ndjson`,
# not its own directory. @decided 2026-09-26: typryx's four event types
# (typed_answer, typed_unanswered, typed_refused, calibration_drift) are
# registered in agent-passport SPEC 6.2 (agent-passport#67), so the earlier
# reason for keeping this journal off the bus (an unregistered source
# trailryx-seal's *.ndjson import would pick up blind) no longer holds. What
# this does NOT yet mean: typryx emits `agent-event/v1.0`, a schema version
# trailryx-agentevent does not accept yet (it reads v0.1 through v0.3), so
# trailryx-seal reads every line here and refuses it for `unknown_schema`
# before it ever inspects the event type - measured 2026-09-26 on this
# launcher's own run. The practical outcome is the one ~40 other unmapped or
# unrecognized event types already get on this bus: counted, not sealed - see
# the closing summary and README.md's "Typed answers" section. The LEDGER
# stays under its own directory, `$STACK_UP_HOME/typryx`,
# the way costcrew's own data directory sits beside, not inside, the shared
# bus: nothing reads it as an event stream, so there is no bus for it to join.
if [ "$WITH_TYPED" -eq 1 ]; then
  TYPRYX_REPO="$(pinned_repo typryx)" || { warn "could not fetch typryx; skipping."; WITH_TYPED=0; }
fi
if [ "$WITH_TYPED" -eq 1 ]; then
  migrate_legacy typryx
  TYPRYX_BIN="$BIN_DIR/typryx"
  if foreign_binary typryx; then
    log "typryx: already installed by another tool; using $TYPRYX_BIN"
  elif installed_by_us typryx && ! stale_paths "$MARKERS_DIR/.marker-typryx" "$TYPRYX_REPO/cmd" "$TYPRYX_REPO/internal" "$TYPRYX_REPO/go.mod"; then
    log "typryx: up to date, skipping build"
  else
    log "typryx: building (Go)"
    if ! ( cd "$TYPRYX_REPO" && go build -o "$BUILD_DIR/typryx" ./cmd/typryx ) \
       || ! install_binary typryx "$BUILD_DIR/typryx"; then
      warn "typryx build failed; skipping."; WITH_TYPED=0
    else
      : > "$MARKERS_DIR/.marker-typryx"
    fi
  fi
fi
if [ "$WITH_TYPED" -eq 1 ]; then
  # Generated per run, never committed and never written to disk; see the
  # comment above this block for why that matches scopyx rather than
  # vouchryx's revoke key.
  TYPRYX_SECRET="$( set +o pipefail; LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 40 )"
  # Minted under the deployment's own trust domain, not a fixed local.invalid:
  # the journal is on the shared bus now (see the comment above this block),
  # and an honest agent id there is refused for the correct reason
  # (unknown_schema, see above) rather than a second, unrelated one (foreign
  # trust domain) standing in for it.
  TYPRYX_AGENT="agent://$DEMO_TRUST_DOMAIN/typryx-demo"
  TYPRYX_DIR="$TYPED_STATE_DIR"
  mkdir -p "$TYPRYX_DIR"
  if [ "$TYPED_TRAINING" -eq 1 ]; then
    # Refuse an older typryx now rather than start one that ignores the
    # variable while the operator believes the log is on (it is in v0.3.0+).
    typed_bin_has_training "$TYPRYX_BIN" \
      || die "--typed-training needs typryx v0.3.0 or newer, and $TYPRYX_BIN has no training log. Update the typryx checkout ($TYPRYX_REPO) and run again with --force-install if another tool installed it."
    typed_make_training_dir "$TYPED_TRAINING_DIR" || die "could not create a private training directory at $TYPED_TRAINING_DIR"
    log "typryx training log: ON, $TYPED_TRAINING_DIR (0700, this machine only; no backend answers in it)"
  fi

  # The backend comes from resolve_typed_mode, near the top of this file:
  # --typed-mode's choice when one was made, otherwise `stub` unless the
  # operator exported another before calling this script.
  TYPRYX_BACKEND="$TYPED_BACKEND"
  log "starting typryx on :$TYPRYX_PORT ($TYPRYX_BACKEND backend, journal on the shared bus, ledger under $TYPRYX_DIR)"
  log "typryx data: $TYPED_LEAVES"
  # TYPRYX_ACCEPT_KEY_IN_META: off in typryx by default. On here because the
  # broker started right below forwards a brokered call with only a
  # content-type header - no X-Typryx-Key, no agent identity of its own
  # (tokenfuse crates/gateway/src/mcpbroker.rs) - so this is what lets a
  # tools/call carry its credential at params._meta["typryx/key"] instead,
  # resolved from the broker's own vault before the request ever reaches
  # typryx (typryx#6).
  TYPRYX_ADDR="127.0.0.1:$TYPRYX_PORT" \
  TYPRYX_KEYS="$TYPRYX_SECRET=$TYPRYX_AGENT" \
  TYPRYX_TEMPLATES="$TYPRYX_REPO/examples/templates" \
  TYPRYX_EVENTS="$EVENTS_DIR/typryx.ndjson" \
  TYPRYX_LEDGER_DIR="$TYPED_LEDGER_DIR" \
  TYPRYX_ACCEPT_KEY_IN_META="1" \
    env ${TYPRYX_ENV[@]+"${TYPRYX_ENV[@]}"} "$TYPRYX_BIN" > "$LOGS_DIR/typryx.log" 2>&1 &
  register typryx "$!" TERM
  wait_health typryx "$TYPRYX_PORT" "$!" "/healthz" || \
    warn "typryx did not come up; the rest of the stack is unaffected."
fi

# --------------------------------------------------------------------------
# tokenfuse's MCP credential broker (also --with-typed): fronts typryx.
#
# WHY THIS IS TOKENFUSE'S OWN CODE, UNCHANGED. `tokenfuse mcp-broker` is a
# subcommand of the exact binary this launcher already built for the money
# plane above ($GATEWAY_BIN); nothing in tokenfuse's source is touched for
# this. Wiring it to typryx is a matter of its own documented environment
# contract (tokenfuse docs/12-mcp-credential-broker.md,
# docs/23-mcp-broker-v2.md): a named upstream, a client key, and a scoped
# secret an agent's call can carry without ever holding the real value.
#
# WHY THE CREDENTIAL TRAVELS AS A SECRET HANDLE, NOT A HEADER. A brokered
# `tools/call` reaches typryx with only a content-type header: no
# X-Typryx-Key, no agent identity the broker itself asserts. So the
# credential is the thing being brokered: TOKENFUSE_MCP_SECRETS holds
# typryx's own per-run key, TOKENFUSE_MCP_SECRET_SCOPES limits it to typryx's
# three tools, and a caller's request carries only the handle
# `{{secret:typryx_key}}` at `params._meta["typryx/key"]`, resolved by the
# broker before the request leaves this process. TYPRYX_ACCEPT_KEY_IN_META
# above is the other half: what lets typryx read a credential from that
# `_meta` place at all.
#
# THE CLIENT KEY (TOKENFUSE_MCP_KEYS) is minted fresh per run, the same
# posture as typryx's and scopyx's own just above: a loopback bind does not
# require one, and this launcher mints one anyway so the curl example this
# run prints shows the real shape a real deployment would need, not a
# shortcut that only works here.
#
# ITS OWN EVENT FILE. TOKENFUSE_EVENTS_PATH here is the broker's, never the
# gateway's ($EVENTS_FILE, tokenfuse.ndjson): two independent process
# invocations writing one file would interleave two writers' lines with
# nothing in the record to tell them apart.
# --------------------------------------------------------------------------
# The typed risk signal (--typed-risk-signal): typryx's answer in front of
# wardryx, for the MCP broker only.
#
# `typryx wardryx-proxy` (typryx v0.4.0, typryx#17) is a reverse proxy between a
# caller and wardryx. It forwards everything unchanged; the one exception is a
# POST /v1/decide that carries the `tool_call` tokenfuse v1.5.0's broker now
# sends (tokenfuse#353), for which it asks typryx in-process "what risk class is
# this call" and appends the answer as one `signals` entry. wardryx v1.2.0 reads
# it through a `hold_if_signal` policy rule (wardryx#81), which can turn an allow
# into a hold and nothing else. Two holds are seeded, both written only under
# --typed-risk-signal: stack-up-typed-risk-hold (invariant 28) holds a call the signal
# never reaches, and tool-hold (invariant 34) holds a tool call nothing grants. Any other
# policy that holds calls is the operator's to write.
#
# WHO IS POINTED AT IT. Only the broker (BROKER_WARDRYX_ENV, below). The LLM
# gateway keeps talking to wardryx directly, on the estate audit's reasoning
# (J2-DESIGN.md, 2026-10-04): on the model path there is no pending tool call to
# classify (tools are only offered), and a hosted backend's median latency would
# push most decisions past the gateway's own decision timeout, which under its
# fail-closed mode refuses them. The signal is about a tool call, and only the
# broker sends one. The proxy binds
# loopback like everything here; "only the broker can reach it" is as strong as
# loopback is on this machine, which is to say any local process can, and it
# carries no key because the broker cannot add an X-Typryx-Key header and typryx
# refuses a wide bind without one, so widening the bind is refused too.
#
# NO JOURNAL, NO LEDGER, NO KEYS, NO TRAINING LOG for the proxy (see
# TYPRYX_PROXY_ENV, resolve_typed_mode): it would be a second writer of files
# the service owns. The answer's id travels in the signal into wardryx's own
# decision record instead.
BROKER_WARDRYX_ENV=()
if [ "$TYPED_RISK_SIGNAL" -eq 1 ]; then
  [ "$WITH_TYPED" -eq 1 ] \
    || die "--typed-risk-signal needs typryx, and typryx did not come up (see the warning above); refusing to start a broker whose policy plane would carry no signal."
  # A typryx older than v0.4.0 has no `wardryx-proxy` subcommand, and one whose
  # checkout lacks the starter template has nothing to ask. Both are refused
  # now, naming what to update, rather than at a proxy that exits at start.
  bin_reads_setting "$TYPRYX_BIN" TYPRYX_PROXY_UPSTREAM \
    || die "--typed-risk-signal needs typryx v0.4.0 or newer, and $TYPRYX_BIN has no wardryx-proxy. Update the typryx checkout ($TYPRYX_REPO) and run again with --force-install if another tool installed it."
  [ -f "$TYPRYX_REPO/examples/templates/action.risk_class.json" ] \
    || die "--typed-risk-signal needs typryx's action.risk_class template, and $TYPRYX_REPO/examples/templates has none. Update the typryx checkout ($TYPRYX_REPO)."
  log "starting typryx wardryx-proxy on :$TYPRYX_PROXY_PORT (in front of wardryx on :$WARDRYX_PORT; the broker only)"
  log "typryx risk signal data: $TYPED_RISK_LEAVES"
  TYPRYX_PROXY_ADDR="127.0.0.1:$TYPRYX_PROXY_PORT" \
  TYPRYX_PROXY_UPSTREAM="http://127.0.0.1:$WARDRYX_PORT" \
  TYPRYX_TEMPLATES="$TYPRYX_REPO/examples/templates" \
    env ${TYPRYX_PROXY_ENV[@]+"${TYPRYX_PROXY_ENV[@]}"} "$TYPRYX_BIN" wardryx-proxy > "$LOGS_DIR/typryx-wardryx-proxy.log" 2>&1 &
  register typryx-wardryx-proxy "$!" TERM
  # /healthz is forwarded to wardryx like every other request, so a 200 here is
  # the proxy up AND wardryx answering through it.
  wait_health typryx-wardryx-proxy "$TYPRYX_PROXY_PORT" "$!" "/healthz" \
    || die "typryx wardryx-proxy did not come up (see $LOGS_DIR/typryx-wardryx-proxy.log); refusing to point the broker at it."
  # The broker's policy gate is OFF unless TOKENFUSE_WARDRYX_MODE and _URL are
  # both set (tokenfuse docs/23-mcp-broker-v2.md section 2), so pointing the URL
  # alone would change nothing. enforce, the same mode the gateway runs in here,
  # so a hold_if_signal hold refuses the call instead of annotating it. The rule
  # that holds a call the signal never reaches is seeded with the wardryx policy
  # above (invariant 28), so a call with no signal is held, not allowed. enforce also means a call with no x-fuse-agent-id is refused 400
  # identity_required, which the example this run prints already carries. The
  # fail mode is closed, as on the gateway: a call wardryx cannot answer is refused,
  # not allowed. The key is this run's enforcement-point key, as the gateway's is.
  BROKER_WARDRYX_ENV=(
    "TOKENFUSE_WARDRYX_MODE=enforce"
    "TOKENFUSE_WARDRYX_URL=http://127.0.0.1:$TYPRYX_PROXY_PORT"
    "TOKENFUSE_WARDRYX_KEY=$WARDRYX_PEP_KEY"
    "TOKENFUSE_WARDRYX_FAILMODE=closed"
    "TOKENFUSE_WARDRYX_TIMEOUT_MS=2000"
    "TOKENFUSE_MCP_WARDRYX_TIMEOUT_MS=$RISK_DECIDE_TIMEOUT_MS"
  )
fi

if [ "$WITH_TYPED" -eq 1 ]; then
  BROKER_SECRET="$( set +o pipefail; LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 40 )"
  log "starting tokenfuse-mcp-broker on :$BROKER_PORT (fronting typryx on :$TYPRYX_PORT)"
  # DLP and the tool scan BLOCK: a secret in a tool's arguments is refused, and a
  # tool whose description reads as poisoned is not offered. Both are literals here,
  # so a caller cannot change them. They were shadow and warn before this, and no
  # run has yet shown whether the scan refuses one of typryx's own tools.
  # env ${BROKER_WARDRYX_ENV[@]+...} on its own line, the way the gateway's
  # starts carry DELEG_ENV: the secrets above it stay prefix assignments (never
  # an argument to env), and the launch line stays `"$GATEWAY_BIN" mcp-broker`
  # at the command position, which is what the gateway gates exclude it by.
  TOKENFUSE_MCP_ADDR="127.0.0.1:$BROKER_PORT" \
  TOKENFUSE_MCP_UPSTREAM="http://127.0.0.1:$TYPRYX_PORT/mcp" \
  TOKENFUSE_MCP_UPSTREAMS="typryx=http://127.0.0.1:$TYPRYX_PORT/mcp" \
  TOKENFUSE_MCP_KEYS="$BROKER_SECRET:stack-up-demo" \
  TOKENFUSE_MCP_SECRETS="typryx_key=$TYPRYX_SECRET" \
  TOKENFUSE_MCP_SECRET_SCOPES="typryx_key=tools:ask|ask_freeform|list_questions" \
  TOKENFUSE_EVENTS_PATH="$EVENTS_DIR/tokenfuse-mcp.ndjson" \
  TOKENFUSE_MCP_DLP_PII="$PII_MODE" \
  TOKENFUSE_MCP_DLP="block" \
  TOKENFUSE_MCP_SCAN="block" \
  env ${BROKER_WARDRYX_ENV[@]+"${BROKER_WARDRYX_ENV[@]}"} \
    "$GATEWAY_BIN" mcp-broker > "$LOGS_DIR/tokenfuse-mcp-broker.log" 2>&1 &
  register tokenfuse-mcp-broker "$!" TERM
  wait_health tokenfuse-mcp-broker "$BROKER_PORT" "$!" "/healthz" || \
    warn "tokenfuse-mcp-broker did not come up; typryx is still reachable directly on :$TYPRYX_PORT."
fi

# --------------------------------------------------------------------------
# Wave 2 (optional): the four tools that are installed, not started.
#
# None of these is a server. qryx scans a path and exits; mockryx fires at a
# gateway you name and exits; engram is a library plus a CLI plus a stdio-only
# MCP server over a local file; verdryx is a CLI over a local file. So there is
# no port to wait on and no process to register. "Up" for them means exactly
# two things: the executable is at the path the rest of the stack looks for,
# and its store exists.
#
# Each is independently optional and never fatal - a missing Go or Python
# toolchain, a failed build, or a binary another tool owns all end with a line
# saying so and the run continuing.
# --------------------------------------------------------------------------

TOOLS_INSTALLED=()

# install_go_tool <name> [alt-repo-casing...] - build ./cmd/<name> and install.
#
# The tool's repository is its own name, with one exception: agent-conform is
# one command of agent-stack-go, the shared contract module, so its repository
# is agent-stack-go and its build also depends on that module's library
# directories (chain, event, delegation, passport), which a change in must
# rebuild it, not just a change under cmd/.
install_go_tool() {
  local name="$1"; shift
  local repo repo_name="$name"
  local watch=()
  case "$name" in
    agent-conform) repo_name="agent-stack-go" ;;
  esac
  repo="$(pinned_repo "$repo_name" "$@")" || { warn "could not fetch $name; skipping it."; return 1; }
  watch=("$repo/cmd" "$repo/internal" "$repo/go.mod")
  case "$name" in
    agent-conform) watch+=("$repo/chain" "$repo/event" "$repo/delegation" "$repo/passport") ;;
  esac
  migrate_legacy "$name"
  if foreign_binary "$name"; then
    log "$name: already installed by another tool; using $BIN_DIR/$name"
    TOOLS_INSTALLED+=("$name"); return 0
  fi
  if installed_by_us "$name" \
     && ! stale_paths "$MARKERS_DIR/.marker-$name" "${watch[@]}"; then
    log "$name: up to date, skipping build"
    TOOLS_INSTALLED+=("$name"); return 0
  fi
  log "$name: building (Go)"
  if ! ( cd "$repo" && go build -o "$BUILD_DIR/$name" "./cmd/$name" ) \
     || ! install_binary "$name" "$BUILD_DIR/$name"; then
    warn "$name build failed; skipping it. Its plane will be dark until it is installed."
    return 1
  fi
  : > "$MARKERS_DIR/.marker-$name"
  TOOLS_INSTALLED+=("$name")
  return 0
}

# install_py_tool <name> <console-script> <pip-extras> <import-check>
#                 [alt-repo-casing...]
# Install the package into its own virtualenv and put the console script where
# the stack looks for it.
#
# <pip-extras> is appended to the path pip is given, e.g. "[mcp]". It is not
# cosmetic: engram's MCP server is an OPTIONAL extra, so a plain install
# produces an `engram-mcp` that exists, is executable, parses `--help` fine,
# and dies on an ImportError the moment something actually speaks MCP to it.
#
# <import-check> is the module that must import afterwards, which is what turns
# the above from "found out in production" into "found out here". Checking the
# console script itself is not enough for exactly the reason above: argparse
# runs before the import that fails.
#
# The virtualenv lives under the SHARED home, not under ~/.stack-up, on
# purpose: a Python console script is a shebang line pointing at the exact
# interpreter it was installed with, so the venv is part of the delivered
# artifact, not this installer's scratch space. Putting it in our own state
# directory would mean deleting our cache silently breaks an executable
# somebody else is running.
install_py_tool() {
  local name="$1" script="$2" extras="$3" import_check="$4"; shift 4
  local repo venv="$VENV_DIR/$name"
  repo="$(pinned_repo "$name" "$@")" || { warn "could not fetch $name; skipping it."; return 1; }
  migrate_legacy "$script"
  if foreign_binary "$script"; then
    log "$script: already installed by another tool; using $BIN_DIR/$script"
    TOOLS_INSTALLED+=("$script"); return 0
  fi
  # The import check is part of "up to date" on purpose, not just part of a
  # fresh install: a venv left behind by an older stack-up that installed
  # without the extras is present, executable and stale-free, and would be
  # skipped forever while its plane stays broken. Failing the check here drops
  # through to a reinstall instead.
  if [ -x "$venv/bin/$script" ] && installed_by_us "$script" \
     && "$venv/bin/python" -c "import $import_check" >/dev/null 2>&1 \
     && ! stale_paths "$MARKERS_DIR/.marker-$name" "$repo/pyproject.toml" "$repo/$name"; then
    log "$name: up to date, skipping install"
    TOOLS_INSTALLED+=("$script"); return 0
  fi
  log "$name: installing into $venv (Python)"
  if [ ! -x "$venv/bin/python" ] && ! python3 -m venv "$venv" >/dev/null 2>&1; then
    warn "$name: could not create a virtualenv at $venv; skipping it."; return 1
  fi
  "$venv/bin/python" -m pip install --quiet --upgrade pip >/dev/null 2>&1
  if ! "$venv/bin/python" -m pip install --quiet "${repo}${extras}" >/dev/null 2>&1; then
    warn "$name: pip install failed; skipping it. Its plane will be dark until it is installed."
    return 1
  fi
  if ! "$venv/bin/python" -c "import $import_check" >/dev/null 2>&1; then
    warn "$name: installed, but \`import $import_check\` fails, so $script would die the first time it is used; skipping it."
    return 1
  fi
  if ! install_binary "$script" "$venv/bin/$script"; then
    return 1
  fi
  : > "$MARKERS_DIR/.marker-$name"
  TOOLS_INSTALLED+=("$script")
  return 0
}

if [ "$WANT_GO_TOOLS" -eq 1 ]; then
  # qryx pins a newer Go toolchain than mockryx and downloads it on the first
  # build, which is slow but automatic (GOTOOLCHAIN=auto is the default).
  install_go_tool qryx Qryx
  install_go_tool mockryx Mockryx
  # The on-box chain verifier (agent-stack-go v1.1.0, agent-stack-go#66). Not a
  # server: routines.sh's `chain-verify` runs `agent-conform watch-dir` over
  # $EVENTS_DIR and it appends one chain_broken event per NEW break to its own
  # agent-conform.ndjson there, which heraldyx already reads. Skipped with the
  # other tools by --no-tools and --only money.
  install_go_tool agent-conform
fi

if [ "$WANT_PY_TOOLS" -eq 1 ]; then
  install_py_tool engram  engram-mcp "[mcp]" mcp     Engram
  install_py_tool verdryx verdryx   ""       verdryx Verdryx
fi

# Once everything that could have been migrated has been, retire the old bin
# directory - but only if it is empty, so anything we did not recognise is
# left for a human to look at rather than deleted on a guess.
rmdir "$LEGACY_BIN_DIR" 2>/dev/null

# ---- stores ---------------------------------------------------------------
#
# Created with each tool's OWN code, never with hand-written SQL: the schema is
# then whatever that version of the tool says it is, and stays right when the
# tool's schema moves. Created only if absent - an existing store may hold real
# work, and this script has no business deciding otherwise.
#
# Created EMPTY, and not seeded. Unlike the demo dataset the money plane gets
# (which lives in a cloud process that keeps it in memory and forgets it on
# exit), these are files on disk that the rest of the stack reads as ground
# truth. Demo rows in them are indistinguishable from a customer's own rows,
# permanently. An empty plane that says it is empty is the honest outcome; if
# that reads badly, the fix belongs in whatever renders the empty state.

# ensure_store <label> <venv-name> <path> <python-source-on-stdin>
ensure_store() {
  local label="$1" venv="$VENV_DIR/$2" path="$3"
  if [ -e "$path" ]; then
    log "$label: store already exists at $path (left untouched)"
    return 0
  fi
  [ -x "$venv/bin/python" ] || return 1
  if "$venv/bin/python" - "$path" >/dev/null 2>&1; then
    log "$label: created an empty store at $path"
  else
    warn "$label: could not create $path; that plane will stay dark."
    return 1
  fi
}

if [ "$WANT_PY_TOOLS" -eq 1 ] && [ -x "$VENV_DIR/engram/bin/python" ]; then
  ensure_store memory engram "$ENGRAM_DB" <<'PY'
import sys
from engram import Engram

Engram(sys.argv[1])
PY
fi

if [ "$WANT_PY_TOOLS" -eq 1 ] && [ -x "$VENV_DIR/verdryx/bin/python" ]; then
  ensure_store quality verdryx "$VERDRYX_DB" <<'PY'
import sys
from verdryx.store import Store

with Store.open(sys.argv[1]):
    pass
PY
fi

# --------------------------------------------------------------------------
# Trailryx (optional): the estate's record plane. Everything above this line
# either is a plane being governed or produced the demo traffic describing
# it; this is the one thing that reads what they all just did and seals it,
# which is why it runs last rather than beside any of them.
#
# It is a ONE-SHOT import here, so a fresh clone ends with a sealed, provable
# record within the same run that produced the data. routines.sh also has a
# "trailryx-seal" routine that runs the identical command on a timer, for
# events that arrive after this run's demo (real gateway traffic, a later
# scopyx call). Both exist because they answer different questions: "does
# ./up.sh end with a record" is this block, "does the record stay current
# afterwards" is the routine. Running both against the same file is safe by
# design: the importer remembers where it stopped in each file and takes
# only what is new, so a second call that finds nothing new costs a file read
# and says so, not a duplicate.
# --------------------------------------------------------------------------

if [ "$WANT_RECORDS" -eq 1 ]; then
  TRAILRYX_REPO="$(pinned_repo trailryx Trailryx)" || { warn "could not fetch trailryx; skipping the record plane."; WANT_RECORDS=0; }
fi
if [ "$WANT_RECORDS" -eq 1 ]; then
  migrate_legacy trailryx-node
  migrate_legacy trailryx-verify
  NODE_BIN="$BIN_DIR/trailryx-node"
  VERIFY_BIN="$BIN_DIR/trailryx-verify"
  if foreign_binary trailryx-node || foreign_binary trailryx-verify; then
    # Same shape as tokenfuse's own pair-check above, softened from `die` to
    # `warn`: tokenfuse is mandatory and this plane is not, so a stranger
    # missing one binary of the pair should lose the record plane, not the run.
    if [ -x "$NODE_BIN" ] && [ -x "$VERIFY_BIN" ]; then
      log "trailryx: node + verify already installed by another tool; using those"
    else
      warn "trailryx: $BIN_DIR holds another tool's install but not both binaries; skipping the record plane (pass --force-install to replace it)."
      WANT_RECORDS=0
    fi
  elif installed_by_us trailryx-node && installed_by_us trailryx-verify \
     && ! stale_paths "$MARKERS_DIR/.marker-trailryx" "$TRAILRYX_REPO/crates" "$TRAILRYX_REPO/Cargo.toml" "$TRAILRYX_REPO/Cargo.lock"; then
    log "trailryx: node + verify up to date, skipping build"
  else
    log "trailryx: building node + verify (Rust release; core and verifier take zero third-party dependencies, so this never reaches the network)"
    if ! ( cd "$TRAILRYX_REPO" && cargo build --release -p trailryx-node -p trailryx-verify ) \
       || ! install_binary trailryx-node "$TRAILRYX_REPO/target/release/trailryx-node" \
       || ! install_binary trailryx-verify "$TRAILRYX_REPO/target/release/trailryx-verify"; then
      warn "trailryx build failed; skipping the record plane. Everything above is unaffected."
      WANT_RECORDS=0
    else
      : > "$MARKERS_DIR/.marker-trailryx"
    fi
  fi
fi

# seal_node <trailryx-node arguments>: every call to the record plane goes through here, so
# the signer is set in one place (invariant 30). When keyryx is up for this run, custody
# signs each sealed root under trailryx-root: TRAILRYX_SIGNER=keyryx, custody's URL, the
# record-seal credential, and the folder the witness writes its attestations to. When it
# is not, the signer variables are removed, so one exported in the caller's shell cannot
# sign or queue a root by accident. trailryx v1.5.0 refuses a keyryx signer without the pin, so
# the pin (TRAILRYX_KEYRYX_KID, record_key_pin, invariant 31) travels with the signer.
seal_node() {
  if [ "$KEYRYX_SIGNING" -eq 1 ]; then
    TRAILRYX_SIGNER=keyryx \
    TRAILRYX_KEYRYX_URL="http://127.0.0.1:$KEYRYX_PORT" \
    TRAILRYX_KEYRYX_KID="$KEYRYX_RECORD_KID" \
    TRAILRYX_KEYRYX_CREDENTIAL_FILE="$KEYRYX_TRAILRYX_KEY_PATH" \
    TRAILRYX_WITNESS_ATTESTATIONS="$KEYRYX_WITNESS_DIR/attestations" \
      "$NODE_BIN" "$@"
  else
    env -u TRAILRYX_SIGNER -u TRAILRYX_KEYRYX_URL -u TRAILRYX_KEYRYX_KID -u TRAILRYX_KEYRYX_CREDENTIAL_FILE -u TRAILRYX_WITNESS_ATTESTATIONS \
      "$NODE_BIN" "$@"
  fi
}

RECORDS_WRITTEN=0
RECORDS_LOST=0
RECORDS_SEALED=0
if [ "$WANT_RECORDS" -eq 1 ] && ! mkdir -p "$RECORDS_DIR"; then
  warn "trailryx: could not create $RECORDS_DIR; skipping the record plane."
  WANT_RECORDS=0
fi
if [ "$WANT_RECORDS" -eq 1 ]; then
  log "sealing a record of this run into $RECORDS_DIR (trust domain $DEMO_TRUST_DOMAIN)"
  : > "$LOGS_DIR/trailryx.log"
  # Every *.ndjson file in the shared directory, not just tokenfuse's own:
  # "what the other planes did" means wardryx's and scopyx's event logs too,
  # the same directory heraldyx already reads as a whole for the same reason.
  shopt -s nullglob
  for ev in "$EVENTS_DIR"/*.ndjson; do
    out="$(seal_node events --file "$ev" --data "$RECORDS_DIR" --tenant "$RECORDS_TENANT" --trust-domain "$DEMO_TRUST_DOMAIN" --seal-records 500 2>&1)"
    rc=$?
    { printf -- '--- %s ---\n' "$ev"; printf '%s\n' "$out"; } >> "$LOGS_DIR/trailryx.log"
    if [ "$rc" -ne 0 ]; then
      warn "trailryx: importing $(basename "$ev") failed (see $LOGS_DIR/trailryx.log)"
      continue
    fi
    # Parsed from trailryx-node's own report line rather than re-derived, so
    # this total can never disagree with what the tool itself printed. The
    # "refused:" line is always printed, zeroes included, which is what makes
    # summing it safe even when nothing new was in a file.
    w="$(printf '%s\n' "$out" | sed -n 's/.*, \([0-9][0-9]*\) record(s) written,.*/\1/p' | head -n1)"
    l="$(printf '%s\n' "$out" | awk '/^  refused:/ { s=0; for (i=3;i<=NF;i+=2) s+=$i; print s; exit }')"
    n="$(printf '%s\n' "$out" | grep -c '^sealed ')"
    RECORDS_WRITTEN=$((RECORDS_WRITTEN + ${w:-0}))
    RECORDS_LOST=$((RECORDS_LOST + ${l:-0}))
    RECORDS_SEALED=$((RECORDS_SEALED + ${n:-0}))
  done
  shopt -u nullglob
fi

# --------------------------------------------------------------------------
# Summary + hold
# --------------------------------------------------------------------------

echo
log "the stack is up:"
printf '  %-12s http://127.0.0.1:%s   %s\n' "gateway" "$GATEWAY_PORT" "Anthropic Messages API, enforcing budgets"
printf '  %-12s http://127.0.0.1:%s   %s\n' "cloud"   "$CLOUD_PORT"   "money-plane API (bearer: the cloud key below)"
[ -n "$DASH_URL" ]                 && printf '  %-12s http://127.0.0.1:%s\n' "dashboard" "$DASH_PORT"
[ "$WANT_POLICY" -eq 1 ]           && printf '  %-12s http://127.0.0.1:%s   %s\n' "wardryx" "$WARDRYX_PORT" "policy decision point"
[ "$KEYRYX_SIGNING" -eq 1 ]        && printf '  %-12s http://127.0.0.1:%s   %s\n' "keyryx" "$KEYRYX_PORT" "key custody (wardryx's approval key; signs each sealed record's root)"
[ "$WANT_KEYRYX" -eq 1 ]           && printf '  %-12s http://127.0.0.1:%s   %s\n' "keyryx-wit" "$KEYRYX_WITNESS_PORT" "witness of the record (reads, writes nothing)"
[ "$WANT_IDENTITY" -eq 1 ]         && printf '  %-12s http://127.0.0.1:%s   %s\n' "idryx"   "$IDRYX_PORT"   "identity graph (/api/identities)"

if [ "${#TOOLS_INSTALLED[@]}" -gt 0 ]; then
  echo
  log "installed, not started (no port to connect to; run them when you need them):"
  for t in "${TOOLS_INSTALLED[@]}"; do
    printf '  %-12s %s\n' "$t" "$BIN_DIR/$t"
  done
  # Print the store paths even when empty. If a consumer is running with
  # ENGRAM_MCP_DB or VERDRYX_DB pointed somewhere else, it will read that other
  # file and these will sit unused - which is invisible unless the paths are
  # said out loud once.
  [ -e "$ENGRAM_DB" ]  && printf '  %-12s %s\n' "memory" "$ENGRAM_DB"
  [ -e "$VERDRYX_DB" ] && printf '  %-12s %s\n' "quality" "$VERDRYX_DB"
  echo
  log "those stores start empty and stay empty until you put something in them:"
  for t in "${TOOLS_INSTALLED[@]}"; do
    case "$t" in
      qryx)       printf '  %s scan <path>\n' "$BIN_DIR/qryx" ;;
      mockryx)    printf '  %s run --gateway http://127.0.0.1:%s\n' "$BIN_DIR/mockryx" "$GATEWAY_PORT" ;;
      agent-conform) printf '  %s watch-dir -out %s/agent-conform.ndjson -state %s/routines/agent-conform.state.json %s   # or ./routines.sh run chain-verify\n' "$BIN_DIR/agent-conform" "$EVENTS_DIR" "$STACK_UP_HOME" "$EVENTS_DIR" ;;
      engram-mcp) printf '  %s --db %s        # an agent speaks MCP to this over stdio\n' "$BIN_DIR/engram-mcp" "$ENGRAM_DB" ;;
      verdryx)    printf '  VERDRYX_DB=%s %s eval --help\n' "$VERDRYX_DB" "$BIN_DIR/verdryx" ;;
    esac
  done
fi
echo
# Nothing printed here carries the Cloud key (invariant 26). The link without
# the key is printed; the link with it is in a 0600 file, and the file's path
# and the one line that opens it are printed instead.
if [ -n "$DASH_URL" ]; then
  log "open the dashboard at this link (without its key; the key-bearing link is in a file, below):"
  printf '\033[1;32m  %s\033[0m\n' "$DASH_URL"
else
  log "no dashboard this run."
fi
if [ -n "$DASH_LINK_FILE" ]; then
  if [ "$(uname -s)" = Darwin ]; then DASH_OPENER=open; else DASH_OPENER=xdg-open; fi
  log "the link with its key is in $DASH_LINK_FILE (mode 0600). One line opens it:"
  # shellcheck disable=SC2016
  # The $(cat ...) is text for the operator to run, not an expansion here.
  printf '  %s "$(cat %s)"\n' "$DASH_OPENER" "$DASH_LINK_FILE"
fi
echo
log "the money-plane API takes the cloud key from its file, for example:"
# shellcheck disable=SC2016
# The $(cat ...) is text for the operator to run, not an expansion here.
printf '  curl -H "Authorization: Bearer $(cat %s)" http://127.0.0.1:%s/v1/summary\n' "$CLOUD_KEY_FILE" "$CLOUD_PORT"
echo
if [ -n "${STACK_UP_CLOUD_KEY:-}" ]; then
  log "cloud key: in $CLOUD_KEY_FILE (mode 0600; yours, from STACK_UP_CLOUD_KEY; admin on the cloud, held in its environment and the gateway's; not printed here)"
else
  log "cloud key: in $CLOUD_KEY_FILE (mode 0600; minted fresh this run, admin on the cloud; set STACK_UP_CLOUD_KEY to choose your own; not printed here)"
fi
log "events:  $EVENTS_DIR"
log "logs:    $LOGS_DIR"
log "budget:  the gateway clamps any one run's budget to $RUN_BUDGET_CEILING_USD USD when it comes from the caller, a policy default or the built-in default (--run-budget-ceiling; a Cloud budget is not clamped)"
log "firewall: the gateway runs its agent firewall in $FIREWALL_MODE (--firewall enforce, shadow or off; see README.md, The agent firewall)"
log "pii: the gateway and the MCP broker run tokenfuse's PII masks in $PII_MODE (--pii off, shadow, mask or block; see README.md, The PII masks)"
log "declassify: POST http://127.0.0.1:$GATEWAY_PORT/v1/fuse/declassify clears a run's taint label and needs the header"
log "         x-fuse-declassify-key: $GATEWAY_DECLASSIFY_KEY   (minted fresh this run, held in the gateway's environment only)"
log "admin:   the gateway's admin routes (GET /v1/runs, POST /v1/runs/{id}/kill, GET /v1/keys, GET /v1/policy-plane, GET /v1/agent-ids) need this run's key"
log "         it is in $GATEWAY_ADMIN_KEY_FILE (mode 0600, minted fresh this run, not printed here). For example:"
# shellcheck disable=SC2016
# The $(cat ...) is text for the operator to run, not an expansion here.
printf '  curl -H "Authorization: Bearer $(cat %s)" http://127.0.0.1:%s/v1/runs\n' "$GATEWAY_ADMIN_KEY_FILE" "$GATEWAY_PORT"
log "client:  the gateway admits only a call that carries this run's client key as x-fuse-key (the demo's own calls do)"
log "         it is in $GATEWAY_CLIENT_KEY_FILE (mode 0600, minted fresh this run, not printed here)"
log "wardryx: the policy plane answers the gateway, the MCP broker and scopyx with this run's enforcement-point key; the admin key that changes policies is in $WARDRYX_ADMIN_KEY_FILE (mode 0600, not printed here)"
if [ "$WITH_DELEGATION" -eq 1 ]; then
  log "revoke:  POST http://127.0.0.1:$VOUCHRYX_PORT/v1/revoke   (bearer: key in $DELEG_DIR/revoke.key)"
  log "         survives a restart: ./down.sh then ./up.sh keeps every revocation in force"
  log "console: genaryx's own delegation_revoke button needs these two, unset otherwise:"
  printf '  GENARYX_VOUCHRYX_URL=http://127.0.0.1:%s GENARYX_VOUCHRYX_REVOKE_KEY_FILE=%s\n' \
    "$VOUCHRYX_PORT" "$DELEG_DIR/revoke.key"
fi
if [ "$WANT_NOTIFY" -eq 1 ]; then
  log "mail:    $MAIL_FILE  (what the box would have written to you, unsent)"
fi
if [ "$WANT_KEYRYX" -eq 1 ]; then
  log "witness: its findings are $KEYRYX_ALERTS_FILE, off the bus; heraldyx reads them, and so does a console started with"
  printf '  GENARYX_EVENTS_EXTRA=%s\n' "$KEYRYX_ALERTS_FILE"
fi
if [ "$WITH_TYPED" -eq 1 ]; then
  log "typryx:  http://127.0.0.1:$TYPRYX_PORT  (key: $TYPRYX_SECRET, $TYPRYX_BACKEND backend, minted fresh this run)"
  printf '  curl -s -X POST http://127.0.0.1:%s/v1/ask -H "X-Typryx-Key: %s" -H "Content-Type: application/json" -d '"'"'{"template":"eval.outcome_met","state":{"task":"2+2","final_answer":"4"}}'"'"'\n' \
    "$TYPRYX_PORT" "$TYPRYX_SECRET"
  log "         data:    $TYPED_LEAVES"
  log "         journal: $EVENTS_DIR/typryx.ndjson (on the shared bus; trailryx-seal reads it and refuses it for unknown_schema, see below)   ledger: $TYPED_LEDGER_DIR"
  if [ "$TYPED_TRAINING" -eq 1 ]; then
    log "         training log: $TYPED_TRAINING_DIR (on this machine only; export with: typryx export --training --training-dir $TYPED_TRAINING_DIR --ledger $TYPED_LEDGER_DIR --out train.jsonl)"
  fi
  log "broker:  http://127.0.0.1:$BROKER_PORT/mcp  (key: $BROKER_SECRET, minted fresh this run, fronts typryx as upstream \"typryx\")"
  # x-fuse-agent-id, in the example itself, is not decoration: the broker's
  # own tool_call record needs an agent id from SOMEWHERE (this header, or an
  # XAA/client-cert identity this sandbox has neither of), and agent-passport
  # SPEC 6.1 forbids a fabricated one, so tokenfuse counts and silently skips
  # writing the record for a call that names nobody (tokenfuse
  # crates/gateway/src/mcpbroker.rs, emit_tool_call). Measured 2026-09-26 on
  # this launcher: the same call with the header omitted served the answer
  # identically and left $EVENTS_DIR/tokenfuse-mcp.ndjson empty.
  printf '  curl -s -X POST http://127.0.0.1:%s/mcp -H "x-fuse-key: %s" -H "X-Fuse-Mcp-Upstream: typryx" -H "x-fuse-agent-id: agent://%s/mcp-broker-demo" -H "Content-Type: application/json" -d '"'"'{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ask","arguments":{"template":"eval.outcome_met","state":{"task":"2+2","final_answer":"4"}},"_meta":{"typryx/key":"{{secret:typryx_key}}"}}}'"'"'\n' \
    "$BROKER_PORT" "$BROKER_SECRET" "$DEMO_TRUST_DOMAIN"
  log "         its own events: $EVENTS_DIR/tokenfuse-mcp.ndjson (needs x-fuse-agent-id above or the call is served but the record is skipped, unattributed)"
  if [ "$TYPED_RISK_SIGNAL" -eq 1 ]; then
    log "risk:    typryx wardryx-proxy on http://127.0.0.1:$TYPRYX_PROXY_PORT in front of wardryx; ONLY the broker is pointed at it (the gateway talks to wardryx directly)"
    log "         data:    $TYPED_RISK_LEAVES"
    log "         policy:  stack-up-typed-risk-hold holds a brokered call whose risk class is destructive, external_send or financial at 0.8 or more, and any brokered call the signal never reaches; an approval lifts one call (invariant 28)"
    log "         policy:  tool-hold holds a brokered tool call nothing grants, and the example above is granted its one tool; model calls pass (invariant 34)"
  fi
fi
if [ "$WANT_RECORDS" -eq 1 ]; then
  echo
  log "record:  $RECORDS_WRITTEN record(s) sealed across $RECORDS_SEALED segment(s) in $RECORDS_DIR"
  log "         $RECORDS_LOST line(s) produced no record (trailryx-agentevent documents why; this is expected, not an error)"
  # What the record is, said once: signed through keyryx, or unsigned under the opt-out
  # (the weaker setting) or because custody did not come up this run (invariant 30).
  if [ "$WITHOUT_KEYRYX" -eq 1 ]; then
    warn "record: UNSIGNED. --without-keyryx is the weaker setting: the record pack is unsigned, and nothing witnesses the record. Run without the flag to sign it through keyryx."
  elif [ "$KEYRYX_SIGNING" -eq 1 ]; then
    log "         signed through keyryx: custody signs each sealed root under trailryx-root (ES384), pinned in $KEYRYX_RECORD_KID_FILE; the witness reads the record from its own process"
  else
    warn "record: UNSIGNED this run, because keyryx did not come up or its record key was refused (see the warning above and $LOGS_DIR/keyryx.log): the record pack is unsigned."
  fi
  log "read it back with a completeness proof:"
  printf '  %s read --data %s --tenant %s --all\n' "$NODE_BIN" "$RECORDS_DIR" "$RECORDS_TENANT"
  log "pack it and check it offline, no network, no config, no state:"
  pack_env=""
  [ "$KEYRYX_SIGNING" -eq 1 ] && pack_env="TRAILRYX_WITNESS_ATTESTATIONS=$KEYRYX_WITNESS_DIR/attestations "
  printf '  %s%s read --data %s --tenant %s --all --pack %s/trailryx.pack\n' "$pack_env" "$NODE_BIN" "$RECORDS_DIR" "$RECORDS_TENANT" "$RECORDS_DIR"
  printf '  %s %s/trailryx.pack\n' "$VERIFY_BIN" "$RECORDS_DIR"
fi
log "send it traffic by pointing an agent's Anthropic base URL at the gateway (see README.md)."
echo
log "running. Press Ctrl-C to stop everything cleanly."

# Block until a signal, and notice if a service dies underneath us.
while :; do
  for entry in "${STARTED[@]}"; do
    name="${entry%%:*}"; pid="${entry#*:}"; pid="${pid%%:*}"
    if ! kill -0 "$pid" 2>/dev/null; then
      warn "$name (pid $pid) exited unexpectedly; see $LOGS_DIR/$name.log. Shutting down."
      cleanup 1
    fi
  done
  sleep 2
done
