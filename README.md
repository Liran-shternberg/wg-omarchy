# wg-omarchy

A WireGuard toggle for the [Omarchy](https://omarchy.org) Quattro bar, with live
traffic statistics.

![WireGuard VPN panel, disconnected and connected](preview.png)

A key icon sits in the bar, dim while the tunnel is down and lit while it is
up. Clicking it opens a panel with the live status, throughput, the tunnel
address, and the ON/OFF switch; turning the tunnel on or off drives
`sudo wg-quick up|down <interface>` through an inline sudo password prompt.

## Stats

Everything in the panel comes from sources any user can read, so the numbers
keep updating without ever asking for the sudo password again:

- **Throughput** — `↓`/`↑` rates from `/sys/class/net/<interface>` counters,
  sampled once per second while the panel is open.
- **Received / sent** — totals for the current tunnel, reset when the interface
  is recreated.
- **Sparkline** — the last 60 samples (one minute) of download and upload.
- **Uptime** — time since the interface was created, from its sysfs directory.
- **Address** — the tunnel IP, click to copy.
- **Exit IP** — the public IP and country seen from inside the tunnel, which is
  what proves traffic is actually routing through it.
- **Tooltip** — hovering the bar icon shows the live rates and tunnel address
  while the panel is closed.

Middle-clicking the bar icon copies the tunnel address straight to the
clipboard.

Peer keys, endpoints and handshakes are deliberately not shown: `wg show`
needs root, and the widget does not keep your sudo password to run it.

## Install

Requires Omarchy Quattro (the `omarchy plugin` command and the Quattro shell).

```bash
omarchy plugin add https://github.com/Liran-shternberg/wg-omarchy.git --enable
```

Then make sure a tunnel config exists at `/etc/wireguard/wg0.conf`.

## Settings

Configured per widget in the Omarchy section settings or `shell.json`:

| Key | Default | Meaning |
| --- | --- | --- |
| `interface` | `wg0` | Interface to toggle and measure. |
| `refreshIntervalSec` | `5` | Poll rate while the panel is closed (the open panel samples every second). |
| `showPublicIp` | `true` | Look up the public IP and country through the tunnel. |
| `showSparkline` | `true` | Draw the one-minute throughput chart. |
| `units` | `bytes` | Show rates in `bytes` or `bits`. |

## Manage

```bash
omarchy plugin list                      # confirm it is enabled
omarchy plugin disable wg-omarchy
omarchy plugin enable wg-omarchy
omarchy plugin update wg-omarchy         # pull a newer version
```

Move it on the bar:

```bash
omarchy bar move wg-omarchy --section right
```

## Requirements

- Omarchy Quattro.
- `wireguard-tools` (`omarchy pkg add wireguard-tools`).
- A tunnel config at `/etc/wireguard/wg0.conf`, readable only by root.
- `sudo` that asks for a password. The panel prompts for it; passwordless sudo
  is not required.
- `curl` for the exit IP lookup, and `wl-copy` (wl-clipboard) for click-to-copy.
  Both are optional; the rest of the panel works without them.

## Verify the install

```bash
omarchy plugin list | grep wg-omarchy
omarchy plugin validate ~/.config/omarchy/plugins/wg-omarchy
```

Check the tunnel state by hand:

```bash
sudo wg show
ip link show wg0
cat /sys/class/net/wg0/statistics/rx_bytes
```

## Troubleshooting

- **The icon never lights up.** The widget counts the configured interface, and
  still falls back to any `tun`, `tap`, `wg` or `ppp` interface so a tunnel with
  another name is not mistaken for "off". If your tunnel uses a different name,
  set `interface` in the widget settings rather than editing `Widget.qml` — the
  statistics only follow the configured interface.
- **Stats are blank while the tunnel is up.** That is the same cause: the
  configured `interface` is not the one carrying the tunnel.
- **The toggle fails with "Error".** The panel now shows the last line
  `wg-quick` printed. To see the whole thing, run the same command in a
  terminal: `sudo wg-quick up wg0`.
- **Wrong password.** The prompt reopens after a failed attempt; the password
  is held only long enough to pipe it to `sudo -S` over stdin and is cleared
  immediately afterwards, including when the panel is dismissed.
- **Totals jump back to zero.** WireGuard counters live on the interface, so a
  reconnect starts them again; the widget re-baselines instead of plotting the
  drop.
- **Exit IP stays `--`.** The lookup is a single `curl` to `ipinfo.io` with a
  4-second timeout; if the tunnel has no route out, or you disabled
  `showPublicIp`, there is nothing to show. Turn `showPublicIp` off entirely if
  you would rather not make the request.
- **Config missing.** `wg-quick` needs `/etc/wireguard/<interface>.conf`.

## Uninstall

```bash
omarchy plugin remove wg-omarchy
```

## How it works

- **One probe** — every tick a single `sh` pass reads `up`, `since`, `rx`, `tx`,
  `mtu` and the addresses from sysfs and `ip addr`. All of it is world-readable,
  so statistics never need root.
- **Rates** are derived from counter deltas between samples; a new interface
  re-baselines instead of reporting negative traffic.
- **Toggle** — `sudo -S wg-quick up|down <interface>`, with the password piped
  over stdin (never on the command line) and cleared after use.
- **Exit IP** — one `curl` to `ipinfo.io` on connect and when the panel opens
  (at most once a minute), cached until the tunnel drops.
- Everything runs from one `Widget.qml`; no service, timer or helper script.

## License

MIT — see [LICENSE](LICENSE).
