# Civilization VI LAN on a Mac

The Mac setup is scriptable. A few account and in-game steps are not.

## Run the script

On first-time setup, run the script and paste the ZeroTier network ID when asked:

```bash
chmod +x setup-civ6-lan-mac.sh
./setup-civ6-lan-mac.sh
```

You can also pass the ID on the command line:

```bash
./setup-civ6-lan-mac.sh 0123456789abcdef
```

After the Mac is set up, rerunning the script needs no ID. Check the result later with:

```bash
./setup-civ6-lan-mac.sh --check
```

ZeroTier is left disabled at boot. After a restart, rerun `./setup-civ6-lan-mac.sh` to turn it on again.

## What the script does

1. Installs Steam with Homebrew when Steam is missing and Homebrew is present.
2. Installs ZeroTier One from the official macOS package when it is missing.
3. Starts ZeroTier for the current session and disables it from loading on boot.
4. Joins the ZeroTier network and leaves Internet routing on the normal connection.
5. Waits until the node is authorized and has a ZeroTier address.
6. Points `255.255.255.255` at the ZeroTier interface for this session. macOS otherwise sends Civilization VI LAN discovery out the ordinary network adapter.
7. Allows `Civ6.app` through the macOS application firewall when the game is already installed.

## What you still do by hand

1. Sign in to Steam.
2. Install Civilization VI if needed: `open steam://install/289070`.
3. Authorize the new Mac in ZeroTier Central if the network is private. The script prints the node ID.
4. Approve the macOS Local Network prompt for Civilization VI.
5. In the game, open Multiplayer, then Local Network.

## Windows client

The Windows machine has to be on the same ZeroTier network, authorized, and allowed through Windows Firewall. Civilization VI on Windows often sends LAN discovery only out the preferred adapter. If the Windows lobby list stays empty, install [WinIPBroadcast](https://github.com/dechamps/WinIPBroadcast).

Both games need the same in-game version.
