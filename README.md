# aeron-zig

`aeron-zig` wraps the [Aeron C client](https://github.com/aeron-io/aeron) for Zig.
`nemesis-zig` uses it to publish market data. `aeron-proxy` uses it to subscribe
over UDP and republish locally over IPC.

Both projects [pin][pin] `aeron-zig` in `build.zig.zon`. The package includes the generated
bindings and Linux x86-64 libraries for glibc and musl, so consumers don't need to
build Aeron from source.

[pin]: https://github.com/alpacahq/nemesis-zig/blob/develop/build.zig.zon#L8-L11

## Updating Aeron

### Prerequisites

- Docker
- [aeron-driver](https://github.com/alpacahq/aeron-driver) release with both images published (`v<version>` and `v<version>-alpine`)

### Steps

1. Set `AERON_VERSION` in `Makefile` and `.version` in `build.zig.zon` to the new
   version without the `v` prefix.
2. Run `make docker-generate`. It regenerates the bindings and runs the wrapper tests
   before updating `src/aeronc.zig` and the four libraries in `lib/`.

After the PR is merged, tag the release and update the URL and hash in each consumer's `build.zig.zon`.
