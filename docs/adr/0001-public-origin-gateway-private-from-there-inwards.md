# Origin gateways are public and restricted; privacy starts behind them

Every ingress pattern gives its origin gateway a public frontend that admits only known source addresses and requires a client certificate, with everything behind it private. A private-only frontend was rejected even though the patterns were asked for "with private networking": a real edge such as Akamai reaches an origin over the internet, so the edge stand-in would have been proving something the real edge can't do without further connectivity.
