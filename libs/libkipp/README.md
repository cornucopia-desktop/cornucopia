# libkipp

A kipp 2 client: connect with backoff, retain, delete, publish, subscribe and a will, whole lines
in, and the verb/topic/payload split. The will and the subscriptions are sent again after each
reconnect. `facts.odin` keeps kippsrv's facts by topic for an app: a reader thread runs
`facts_wait`, and the app's tick runs `facts_take`.
