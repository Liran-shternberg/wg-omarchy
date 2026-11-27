# wg-omarchy

A WireGuard toggle for the [Omarchy](https://omarchy.org) Quattro bar.

![Preview](preview.png)

A lock icon sits in the bar, dim while the tunnel is down and lit while it is
up. Clicking it opens a panel with the live status, an ON/OFF button, and an
inline sudo password prompt. It drives `sudo wg-quick up wg0` and
`sudo wg-quick down wg0`.

![Demo](Demo.png)

## Install

Requires Omarchy Quattro (the `omarchy plugin` command and the Quattro shell).

```bash
omarchy plugin add https://github.com/Liran-shternberg/wg-omarchy.git --enable
```

Then make sure a tunnel config exists at `/etc/wireguard/wg0.conf`.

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

## Verify the install

```bash
omarchy plugin list | grep wg-omarchy
omarchy plugin validate ~/.config/omarchy/plugins/wg-omarchy
```

Check the tunnel state by hand:

```bash
sudo wg show
ip link show wg0
```

## Troubleshooting

- **The icon never lights up.** The widget treats any `tun`, `tap`, `wg` or
  `ppp` interface as "on" and re-checks every 5 seconds. If your tunnel uses a
  different name, `ip link show wg0` tells you whether it is actually up.
- **The toggle fails with "Error".** Run the same command in a terminal to see
  the real message:
  `sudo wg-quick up wg0`.
- **Wrong password.** The prompt reopens after a failed attempt; the password
  is held only long enough to pipe it to `sudo -S` over stdin and is cleared
  immediately afterwards, including when the panel is dismissed.
- **Config missing.** `wg-quick` needs `/etc/wireguard/wg0.conf`; point it at
  another interface by editing the `wg0` name in `Widget.qml`.

## Uninstall

```bash
omarchy plugin remove wg-omarchy
```

## How it works

- **Status** — `ip link show` every 5 seconds; any tunnel interface means "on".
- **Toggle** — `sudo -S wg-quick up|down wg0`, with the password piped over
  stdin (never on the command line) and cleared after use.
- Everything runs from one `Widget.qml`; no service, timer or helper script.

## License

MIT — see [LICENSE](LICENSE).
