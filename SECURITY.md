# Security notes

- `open-proxy` installs a macOS LaunchDaemon (`app.shunlu.engine`) that runs the bundled mihomo as root so it can create a TUN interface and routes. Review `resources/install-helper.sh` and the app source before installing it.
- The app's local API listens on `127.0.0.1:19097` only. Its default secret is visible in the source and is not designed as a security boundary. Do not expose this port to a network.
- Do not file issues or commit files containing subscription links, node server addresses, passwords, UUIDs, traffic usage, or logs. `resources/subscription.txt`, `resources/providers/*.yaml`, and `resources/meta.json` are ignored.
- Helper uninstall command:
  ```sh
  osascript -e 'do shell script "launchctl bootout system/app.shunlu.engine; rm -f /Library/LaunchDaemons/app.shunlu.engine.plist" with administrator privileges'
  ```
