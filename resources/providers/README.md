# Private provider files

Put your own provider files here. They are ignored by Git because they contain node addresses and credentials.

- `yiyuan.yaml` — initial content of the primary provider (`yiyuan` in `config.yaml`):
  a Clash/mihomo subscription YAML containing a top-level `proxies:` list.
- `mojie.yaml` — optional backup provider (`mojie` in `config.yaml`), same format.

To create them, run a request with a Clash-style User-Agent, for example:

```sh
curl -L -A 'clash.meta' -o resources/providers/yiyuan.yaml "$(cat resources/subscription.txt)"
```

The app refreshes `yiyuan.yaml` from `resources/subscription.txt` itself. It does not refresh the optional backup provider.
