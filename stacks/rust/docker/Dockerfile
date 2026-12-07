# syntax=docker/dockerfile:1
# agent-kit: Rust — release build, distroless runtime (non-root). Set BIN to your binary name
# (workspace: the package name of apps/<name>); the builder's Debian must match the runtime's.
# --locked needs a committed Cargo.lock — that is what makes the image reproducible.
FROM rust:1-bookworm AS build
ARG BIN=app
ENV CARGO_TERM_COLOR=never CARGO_INCREMENTAL=0
WORKDIR /src
COPY . .
RUN --mount=type=cache,target=/usr/local/cargo/registry --mount=type=cache,target=/src/target \
    cargo build --release --locked --bin "${BIN}" && cp "target/release/${BIN}" /out-app

FROM gcr.io/distroless/cc-debian12:nonroot AS runtime
COPY --from=build /out-app /app
USER nonroot:nonroot
EXPOSE 8080
ENTRYPOINT ["/app"]
