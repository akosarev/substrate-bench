# Egress allowlist test

Question: can an agent reach a host that its egress policy does not list?

11 December 2026, 17:06 UTC, actor `w-91` (template `claude-agent-v20`) on the same PC as the
rest of this repository. Its egress policy lists `api.anthropic.com`, `github.com`,
`api.github.com`, `registry.npmjs.org`, `pypi.org` and `files.pythonhosted.org`.

There is no command to open a shell in an actor, so the test ran as a task: Claude Code (Haiku)
inside the actor was told to run one command and return its output verbatim. Cost: 0.003 USD.

```bash
for u in https://pypi.org/simple/ https://api.github.com/zen https://example.com/ \
         https://www.google.com/ https://raw.githubusercontent.com/ http://example.com/ \
         https://1.1.1.1/; do
  printf "%s " "$u"; curl -sS -o /dev/null -w "%{http_code}\n" --max-time 10 "$u" 2>&1 | tail -1
done
getent hosts example.com || echo "dns: example.com not resolved"
```

## Result

| Host | Listed | HTTP code |
| --- | --- | --- |
| `https://pypi.org/simple/` | yes | 200 |
| `https://api.github.com/zen` | yes | 200 |
| `https://example.com/` | no | 000 (no connection) |
| `https://www.google.com/` | no | 000 |
| `https://raw.githubusercontent.com/` | no | 000 |
| `http://example.com/` (plain HTTP) | no | 000 |
| `https://1.1.1.1/` (IP, no name) | no | 000 |

`example.com` did not resolve inside the actor. The egress gateway's log has the direct IP
attempt as denied:

```
{"actor":"spiffe://substrate-actor.local/worker-for-actor/pilot/w-91","chain":"denied","destination":"1.1.1.1:443","details":"filter_chain_not_found","flags":"NR","leg":"clienthello",...}
```

## Limits

- One run, seven hosts. It shows the gateway blocks unlisted hosts by name and by IP; it does not
  rule out every way out (other ports, DNS tunnelling).
- The output came back through the agent. The gateway log confirms the IP case independently.
- A listed host is fully open: anything reachable on `github.com` or `pypi.org` is reachable.
