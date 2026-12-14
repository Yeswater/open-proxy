# Private provider files

The app creates empty placeholders here on first launch and fills `yiyuan.yaml` after you paste a subscription in its onboarding screen. Do not commit real files: they are ignored by Git because they contain node addresses and credentials.

- `yiyuan.yaml` — initial content of the primary provider (`yiyuan` in `config.yaml`):
  a Clash/mihomo subscription YAML containing a top-level `proxies:` list.
- `mojie.yaml` — optional backup provider (`mojie` in `config.yaml`), same format.

The normal way to populate `yiyuan.yaml` is the app's **订阅设置 / 首次使用引导** (paste a full URL, or a site address plus token). It validates the response before replacing the provider and rolls back on failure.

For local development you can still seed files manually with a request using a Clash-style User-Agent, for example:

```sh
curl -L -A 'clash.meta' -o resources/providers/yiyuan.yaml "$(cat resources/subscription.txt)"
```

The app refreshes `yiyuan.yaml` from its local `subscription.txt` itself. It does not refresh the optional backup provider.
