# Pullbox

A small, private torrent downloader for the Mac. Paste a link or drop a `.torrent` file, see what is inside, then choose what to download.

| Night | Day, with the VPN lock stopping everything |
|---|---|
| ![Pullbox home screen in night mode](docs/night.jpg) | ![Pullbox with downloads stopped because the VPN dropped](docs/vpn-lock.jpg) |

## Features

- Magnet links, `https` links to torrents, and `.torrent` files
- Shows every file before anything downloads, so you can pick only the ones you want
- Leaves out files that can run code unless you tick them
- Optional VPN lock: torrent traffic uses only the connection you choose and stops if it drops
- Download and upload limits
- Stops uploading as soon as a download finishes
- Day and night mode

## Privacy and security

- No analytics, accounts, ads or crash reports
- Only encrypted peer connections
- Trackers are the only servers a torrent can make Pullbox contact. Web seeds and other servers it lists are removed
- `https` trackers must have a valid certificate, and trackers are not told the app's name or version
- Peers and trackers on your home network are blocked
- Links opened from other apps only fill in the box. Nothing connects until you press Fetch
- No network connections while nothing is downloading
- Runs in the macOS sandbox, so it can reach only the folder you choose
- Finished files are marked for a macOS safety check before they open

### Limits

- Without a VPN, peers and trackers can see your IP address. Many trackers use unencrypted connections.
- The VPN lock has been tested by locking to a normal network connection and to a missing VPN, not yet with a real VPN connected.
- The code has not been independently audited.
- There are no automatic updates. See [Updating](#updating).

## Build

You need a Mac with Apple silicon, macOS 27, the Xcode Command Line Tools and [Homebrew](https://brew.sh).

```bash
brew install libtorrent-rasterbar openssl@4
./build.sh
cp -R build/Pullbox.app /Applications/
```

The libraries are copied into the app, so it runs without Homebrew afterwards. The app is signed only for local use, not notarized by Apple, so build it yourself rather than running a copy from someone else.

## Updating

Torrent and encryption code needs security fixes. Every few months, quit Pullbox and rebuild it with the latest libraries:

```bash
brew update && brew install libtorrent-rasterbar openssl@4
./build.sh && rm -rf /Applications/Pullbox.app && cp -R build/Pullbox.app /Applications/
```

## Tests

```bash
./build.sh test
```

This runs the engine tests on your own Mac. `./build.sh test "<magnet>" [interface]` fetches one file list from the real network instead, optionally locked to one interface.

## Code

| File | What it does |
|---|---|
| `Sources/Engine.mm` | Every network and security rule |
| `Sources/Model.swift` | App state, VPN detection, folder access |
| `Sources/Views.swift`, `Sources/Theme.swift` | The interface |
| `Tests/EngineTest.mm` | Engine tests |

## Use it legally

Only download and share files you have the right to. BitTorrent uploads pieces to other people while you download.

## Credits

Built on [libtorrent](https://libtorrent.org) (BSD), [OpenSSL](https://www.openssl.org) (Apache 2.0) and [Boost](https://www.boost.org) (Boost Software License). The look is inspired by [Gitingest](https://gitingest.com). Pullbox is not affiliated with any of them.

## License

[MIT](LICENSE)
