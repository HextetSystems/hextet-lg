# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# CI/local builds compile checked-out source. Release builds inject the
# GoReleaser binary so the container and release archive have identical code.
# renovate: datasource=docker depName=golang
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS source-binary
ARG TARGETOS=linux
ARG TARGETARCH
ARG VERSION=dev
ARG REVISION=unknown
ARG CREATED=unknown
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} go build -trimpath \
    -ldflags="-s -w -X github.com/HextetSystems/hextet-lg/internal/version.Version=${VERSION} -X github.com/HextetSystems/hextet-lg/internal/version.Commit=${REVISION} -X github.com/HextetSystems/hextet-lg/internal/version.Date=${CREATED}" \
    -o /out/hextet-lg ./cmd/hextet-lg

FROM scratch AS release-binary
COPY container-binary/hextet-lg /out/hextet-lg

# renovate: datasource=docker depName=gcr.io/distroless/static-debian13
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5 AS runtime-base
ARG VERSION=dev
ARG REVISION=unknown
ARG CREATED=unknown
LABEL org.opencontainers.image.title="hextet-lg" \
      org.opencontainers.image.description="Hextet Looking Glass: a web looking glass for OpenBGPD (bgplgd)" \
      org.opencontainers.image.source="https://git.hextet.net/HextetSystems/hextet-lg" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.created="${CREATED}" \
      org.opencontainers.image.licenses="BSD-2-Clause"
USER 65532:65532
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 CMD ["/hextet-lg", "healthcheck"]
ENTRYPOINT ["/hextet-lg"]
CMD ["--config", "/etc/hextet-lg/config.yaml"]

FROM runtime-base AS release-image
COPY --from=release-binary --chown=65532:65532 /out/hextet-lg /hextet-lg
COPY --chown=65532:65532 container/asn-cache /var/lib/hextet-lg

FROM runtime-base AS source-image
COPY --from=source-binary --chown=65532:65532 /out/hextet-lg /hextet-lg
COPY --chown=65532:65532 container/asn-cache /var/lib/hextet-lg
