# Builds a release on hexpm's Alpine Elixir image and runs it on plain Alpine.
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the build image
#   - https://hub.docker.com/_/alpine?tab=tags - for the release image
#
# Renovate bumps these (see renovate.json); keep the Elixir and OTP versions
# in step with .github/workflows/test.yaml, which Renovate updates alongside.

# renovate: datasource=github-tags depName=elixir-lang/elixir extractVersion=^v(?<version>.*)$
ARG ELIXIR_VERSION=1.20.5
# renovate: datasource=github-tags depName=erlang/otp extractVersion=^OTP-(?<version>.*)$
ARG OTP_VERSION=29.1.3
# renovate: datasource=docker depName=alpine
ARG ALPINE_VERSION=3.24.4

ARG BUILDER_IMAGE="hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-alpine-${ALPINE_VERSION}"
ARG RUNNER_IMAGE="alpine:${ALPINE_VERSION}"

FROM ${BUILDER_IMAGE} AS builder

# install build dependencies
# build-base: bcrypt_elixir compiles a NIF.
RUN apk upgrade && apk add build-base git pnpm

# prepare build dir
WORKDIR /app

# install hex + rebar
RUN mix local.hex --force && \
  mix local.rebar --force

# set build ENV
ENV MIX_ENV="prod"

# install mix dependencies
COPY mix.exs mix.lock ./
RUN mix deps.get --only $MIX_ENV
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

# install JS dependencies on their own layer, so they're cached until the
# lockfile changes
COPY assets/package.json assets/pnpm-lock.yaml assets/pnpm-workspace.yaml assets/
RUN mix assets.setup

COPY priv priv

COPY lib lib

COPY assets assets

# compile and build assets
RUN mix assets.deploy

# Changes to config/runtime.exs don't require recompiling the code
COPY config/runtime.exs config/

COPY rel rel
RUN mix release

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
FROM ${RUNNER_IMAGE} AS app

RUN apk upgrade && apk add libstdc++ ncurses-libs

ENV LANG=C.UTF-8

WORKDIR "/app"
RUN chown nobody /app

# set runner ENV
ENV MIX_ENV="prod"

# Only copy the final release from the build stage
COPY --from=builder --chown=nobody:root /app/_build/${MIX_ENV}/rel/table_time ./

USER nobody

# If using an environment that doesn't automatically reap zombie processes, it is
# advised to add an init process such as tini via `apk add tini`
# above and adding an entrypoint. See https://github.com/krallin/tini for details
# ENTRYPOINT ["/sbin/tini", "--"]

CMD ["/app/bin/server"]
