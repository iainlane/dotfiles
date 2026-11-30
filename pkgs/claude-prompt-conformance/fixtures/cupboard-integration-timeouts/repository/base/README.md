# Cupboard integration tests

Run `npm ci`, then `npm test` and `npm run check:types`.

Set `CUPBOARD_FIXTURE_STARTUP_DELAY_MS=6000` when testing timeout behaviour. The
test waits before the first Worker dispatch, and the CLI waits during startup.
The tests still start workerd and a Node process and check their responses.
