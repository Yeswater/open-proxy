# Security notes

- `open-proxy` installs a macOS LaunchDaemon (`app.shunlu.engine`) that runs the bundled mihomo as root so it can create a TUN interface and routes. Review `resources/install-helper.sh` and the app source before installing it.
- The app's local API listens on `127.0.0.1:19097` only. Its default secret is visible in the source and is not designed as a security boundary. Do not expose this port to a network.
- Do not file issues or commit files containing subscription links, node server addresses, passwords, UUIDs, traffic usage, or logs. `resources/subscription.txt`, `resources/providers/*.yaml`, and `resources/meta.json` are ignored.
- The in-app subscription setup stores the link locally at `~/Library/Application Support/Shunlu/subscription.txt` with mode 0600; provider and metadata files are also 0600. The UI only shows the host/path with the token hidden. The download URL is passed to curl via stdin, not process arguments, and fetch errors do not echo the link. Treat the subscription token like a password.
- Helper uninstall command:
  ```sh
  osascript -e 'do shell script "launchctl bootout system/app.shunlu.engine; rm -f /Library/LaunchDaemons/app.shunlu.engine.plist" with administrator privileges'
  ```
