# wg-omarchy

A WireGuard toggle for the [Omarchy](https://omarchy.org) Quattro bar, with live
traffic stats.

![WireGuard VPN panel, disconnected and connected](preview.png)

A key icon sits in the bar, dim while the tunnel is down and lit while it is up.
Click it for uptime, live rates, totals, a one-minute sparkline, the tunnel
address and your exit IP. The switch runs `sudo wg-quick up|down wg0` through an
inline password prompt, and the stats come from sysfs, so they never ask for the
password again. Middle-click the icon to copy the tunnel address.

## Install

```bash
omarchy plugin add https://github.com/Liran-shternberg/wg-omarchy.git --enable
```

Needs Omarchy Quattro, `wireguard-tools`, and a config at
`/etc/wireguard/wg0.conf`. `curl` is used for the exit IP lookup and `wl-copy`
for click-to-copy; both are optional.

## Settings

| Key | Default | Meaning |
| --- | --- | --- |
| `interface` | `wg0` | Interface to toggle and measure. |
| `refreshIntervalSec` | `5` | Poll rate while the panel is closed. |
| `showPublicIp` | `true` | Look up the exit IP and country through the tunnel. |
| `showSparkline` | `true` | Draw the one-minute throughput chart. |
| `units` | `bytes` | Show rates in `bytes` or `bits`. |

## Troubleshooting

- **Icon stays dim, or stats are blank.** The `interface` setting does not match
  the tunnel that is up. Status falls back to any `tun`/`tap`/`wg`/`ppp`
  interface, but stats only follow the configured one.
- **The toggle fails.** The panel shows the last line `wg-quick` printed; run
  `sudo wg-quick up wg0` in a terminal for the full message.
- **Wrong password.** The prompt reopens. The password is only piped to
  `sudo -S` and is cleared immediately, including when the panel is dismissed.
- **Exit IP stays `--`.** No route out, or `showPublicIp` is off. Turn it off if
  you would rather not make the request.
- **Totals reset.** WireGuard counters live on the interface, so a reconnect
  starts them again.

## Uninstall

```bash
omarchy plugin remove wg-omarchy
```

## License

MIT — see [LICENSE](LICENSE).
