# I2P Site Setup

This installer publishes static files through an I2P HTTP Server tunnel. It supports fresh Debian 12+ and Ubuntu 22.04+ systems on amd64 or arm64. A full install changes the host, so review these notes first; it has not been run against a fresh server in this build.

## Install

From the extracted bundle, run `sudo bash installers/i2p-site.sh install`. To publish an existing static-site folder, add `--site-dir /absolute/path/to/site`. Without that option the installer creates a small starter page. The source folder must not contain symbolic links. The installer verifies the official Debian repository signing-key fingerprint or uses the official Ubuntu I2P-maintainers PPA, installs the router, and confirms the site server and router console listen only on loopback.

The static server is bound to `127.0.0.1:8766`; the I2P router console remains on `127.0.0.1:7657`. The installer opens no firewall ports. It does not anonymize the host, SSH, operator, or page content.

## Check, back up, remove

- `sudo bash installers/i2p-site.sh status` shows the local services and, when available, the site's I2P address.
- `sudo bash installers/i2p-site.sh backup` asks for a separate backup passphrase, writes an encrypted backup under `/root/local-server-toolkit-i2p-backups`, and tests it in temporary memory-backed storage. Copy the backup off the server and store its passphrase separately.
- `sudo bash installers/i2p-site.sh restore-test /path/to/backup.gpg` checks an encrypted backup without changing the live I2P key.
- `sudo bash installers/i2p-site.sh uninstall` removes only this site's managed service and tunnel configuration. It deliberately preserves the I2P router package, site files, persistent identity key, and backups.

The I2P address depends on the private site key at `/var/lib/i2p/i2p-config/local-server-toolkit-i2p-site/eepsite.dat`. Keep that key backed up: replacing it changes the site's identity. The source and installer are free; the optional $5 bundle is not a technical requirement and does not unlock features.
