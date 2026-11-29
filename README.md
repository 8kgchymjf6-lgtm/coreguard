# CoreGuard

CoreGuard is a macOS menu bar app for viewing Bitcoin Core node status.

CoreGuard targets Apple Silicon only (`arm64-apple-macos14.0`). Intel Macs are not supported.

## Download

[CoreGuard 1.0 (Build 16)](https://github.com/8kgchymjf6-lgtm/coreguard/releases/tag/v1.0) is available free of charge under the MIT License.

Download the arm64 ZIP, verify its SHA-256 checksum against SHA256SUMS.txt, extract it and move CoreGuard.app to Applications. The current release is ad hoc signed, not Apple-notarized; Gatekeeper may prevent it from opening. Do not disable system-wide security protections. Building from source is also supported.

[Official website](https://8kgchymjf6-lgtm.github.io/coreguard-website/) · [Community support](https://github.com/8kgchymjf6-lgtm/coreguard/issues)

## Connect to a node

1. Start the Bitcoin Core node you want to monitor on this Mac. If you use Bitcoin Core's graphical app, enable RPC with `server=1` in `bitcoin.conf` and restart Bitcoin Core.
2. Open CoreGuard from the macOS menu bar and choose **Choose data folder…**. The usual data folder is `~/Library/Application Support/Bitcoin`.
3. CoreGuard checks the connection immediately. Use **Settings → Node → Advanced RPC settings** to choose a different network or a custom RPC port. Select the root data folder even for test networks.

CoreGuard requests read-only access to the selected folder and saves a security-scoped bookmark so it can reopen the folder after restart. It uses Bitcoin Core's standard RPC cookie and makes read-only JSON-RPC calls to the loopback interface. Configurations that replace cookie authentication or move the cookie out of its standard location require a compatible local Bitcoin Core configuration.

Use **Settings → Node → Tor integration** to select a ControlPort cookie file or its containing folder and test Tor. Selecting the containing folder is recommended because it preserves access when Tor replaces its cookie. The **General** and **Notifications** tabs contain menu bar, login, and notification preferences.

## Build and test

```sh
./build.sh
./Tests/run-tests.sh
```

The shell build writes an ad-hoc-signed, sandboxed app to `build/CoreGuard.app`. `--output` changes the destination and `--install` explicitly replaces the installed copy. The package contains the CoreGuard executable, icon, translations, and privacy manifest.

The full suite uses local mock SOCKS5 and Tor ControlPort listeners. In an environment that blocks listening sockets, use `./Tests/run-tests.sh --rpc-only` and the separate settings, notification, and Tor correlation test scripts. To opt into a live Tor protocol check, run `COREGUARD_RUN_LIVE_TOR=1 ./Tests/run-tor-live-integration-tests.sh`. The separate macOS notification check sends one test notification only when authorization is already enabled.

## Optional future Mac App Store distribution

1. Open `CoreGuard.xcodeproj` in Xcode. Under **Signing & Capabilities**, select the Apple Developer team that will publish CoreGuard and verify that it can register or use `dk.coreguard.app`. The project selects the Utilities category and enables App Sandbox.
2. Set `NSHumanReadableCopyright` in `Info.plist` using the verified publisher name. Build and run the shared **CoreGuard** scheme on a Mac with an existing node.
3. From a fresh profile, select the data folder, restart CoreGuard to verify that folder access persists, and check recovery after a connection loss. Use **Settings → Notifications → Send test notification** to verify system banner delivery.
4. In Xcode, select **Product → Archive**, then **Distribute App → TestFlight & App Store** in Organizer. In App Store Connect, prepare the public privacy policy URL, screenshots, and review notes. The in-app privacy summary is under **Settings → General → Privacy**.

### Local review setup

CoreGuard monitors Bitcoin Core through loopback RPC. App Review can exercise the connection on a local regtest node with its own empty data directory. With a verified `bitcoind` on the shell's PATH, start the isolated node as follows:

```sh
review_data="$(mktemp -d "${TMPDIR:-/tmp}/coreguard-regtest.XXXXXX")"
bitcoind -regtest -datadir="$review_data" -listen=0 -connect=0 -daemon
printf '%s\n' "$review_data"
```

1. Open CoreGuard from the menu bar. Under **Settings → Node → Advanced RPC settings**, choose **Regtest** and apply the change. Leave the custom RPC port blank to use 18443.
2. Choose the printed data directory in CoreGuard. To enter it in the folder picker, press **Shift–Command–G**. CoreGuard reads the local cookie in the `regtest` subdirectory after the node starts.
3. Open the menu bar panel to verify the dashboard. The node starts with no peers, which can be expected in this isolated setup.
4. To finish, stop the isolated node with `bitcoin-cli -regtest -datadir="$review_data" stop` in the same shell.

For direct distribution, `release.sh` supports notarizing a Developer ID-signed build.

## Node health and history

When the locally known blockchain is synchronized but no peers are connected, the peer count is unavailable, or networking is disabled, CoreGuard marks synchronization as unverified. Local synchronization alone does not establish that the node is current with the Bitcoin network.

The blockchain panel shows the difference between the validated block height and the known header height, the latest block time, and a stalled-sync warning if block progress does not move for the configured period. Notification settings include connection loss, Core warnings, and stalled sync. Connection-loss banners are eligible after one minute of continuous observed downtime. Peer and Onion alerts are optional. Daily quiet hours silence banners, and the local alert history retains the latest 50 events per node profile, including inactive networking and low Tor peer share. Alerts saved before profile-specific history appear separately under Earlier alerts without a node profile.

CoreGuard samples peer counts, confirmed Tor peers, sync progress, and node traffic once per minute. The dashboard graphs the number of confirmed Tor peers even while other peers are awaiting verification. If live Tor data is unavailable, the sample has no confirmed peer count. Samples are stored in the local preferences database, separated by node profile, and retained for up to seven days. Users can clear the history from the dashboard. The dashboard provides a copyable diagnostic summary that omits file paths, peer addresses, and Tor cookie contents.

Node profiles store separate Bitcoin data folders, network and RPC port settings, plus optional Tor settings. The menu bar can show the status icon alone or with block height, synchronization percentage, total peers, or confirmed Tor peers. Profiles are checked one at a time.

## Proxy status

The SOCKS status verifies that the configured loopback endpoint accepts a SOCKS5 greeting and offers no-authentication mode. CoreGuard uses local Bitcoin Core RPC, SOCKS5, and Tor ControlPort connections for node monitoring. **Test Tor setup** in Settings triggers a fresh local monitoring update. CoreGuard does not contact an external IP verification service or independently verify the public exit IP address.

The separate Core Onion status comes from Bitcoin Core's `getnetworkinfo` response. This status reflects Bitcoin Core's reported Onion network availability. It does not independently establish whether Tor has a working circuit or whether individual peers use Tor.

The dashboard shows inbound and outbound peer totals separately. The Tor proxy count compares outbound peers whose network uses the configured Tor proxy with all outbound peers. The confirmed count includes only peers whose Bitcoin Core source address and target match a successful live Tor stream with a nonzero circuit ID. Other peers associated with the configured proxy remain pending until CoreGuard can verify them. The count updates as peers reconnect naturally. Source endpoints and peer addresses are used only in memory and are not stored or displayed.

The dashboard and manual Tor diagnostics report bootstrap progress and circuit establishment when available. Missing diagnostic information is treated as unknown, not as confirmation of a working Tor connection. An established circuit does not independently verify every Bitcoin peer or the public exit IP address.

For live circuit status, CoreGuard connects only to the loopback Tor ControlPort at `127.0.0.1:9051`, authenticates with Tor SAFECOOKIE, confirms that Tor's SOCKS listener matches Bitcoin Core's configured onion proxy, and issues read-only `GETINFO` requests plus a per-connection `SETEVENTS STREAM` subscription. The subscription reports source socket addresses for streams created while CoreGuard is listening; it does not change Tor's configuration. CoreGuard reads the configured Tor cookie to compute SAFECOOKIE responses; it does not retain the cookie or send configuration-changing control commands. Tor must expose a local ControlPort with SAFECOOKIE enabled and CoreGuard must be given read access to its cookie. Choose the cookie file or its containing folder and configure the port in **Settings → Node → Tor integration**.

When Bitcoin Core is unavailable, automatic RPC retries back off from 5 seconds up to 60 seconds. A manual Refresh bypasses the delay. The Tor Control row identifies common local ControlPort, authentication, and SOCKS-listener configuration problems separately.

For Tor ControlPort setup and troubleshooting, see [docs/TOR-SETUP.md](docs/TOR-SETUP.md).

The Actions workflow has an optional manual **Run the opt-in live Tor compatibility check** input. Enable it when dispatching the workflow to install Tor and run the live compatibility test; routine CI does not start Tor for this check.

Bitcoin Core warnings from `getblockchaininfo` and `getnetworkinfo` change the menu-bar status icon, appear in its tooltip, and trigger a local notification when a new warning arrives.


## Open source

CoreGuard is free and open source.

Built for privacy, transparency and self-sovereignty,
in the spirit of Bitcoin.

Your node. Your network. Your control.

## License

MIT License. See [LICENSE](LICENSE).

Existing third-party rights and notices remain applicable.

Project repository:
https://github.com/8kgchymjf6-lgtm/coreguard
