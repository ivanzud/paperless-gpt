# Define top-level build arguments
ARG VERSION=docker-dev
ARG COMMIT=unknown
ARG BUILD_DATE=unknown

# Stage 1: Build Vite frontend
FROM docker.io/node:24.24.0-alpine3.24@sha256:0a86784c21bbebb1d901d01fcfb06659da580c0d7e81a712d93e4fa2fb3a89f0 AS frontend

# Set the working directory inside the container
WORKDIR /app

# Install necessary packages
RUN apk add --no-cache git

# Copy package.json and package-lock.json
COPY web-app/package.json web-app/package-lock.json ./

# Install dependencies from the committed lockfile
RUN npm ci

# Copy the frontend code
COPY web-app /app/

# Build the frontend
RUN npm run build

# Stage 2: Build the Go binary
FROM docker.io/golang:1.27.5-alpine3.24@sha256:73ccbb50bd7aee45389a12248d61e76f144a841429551fd6208201b535b09868 AS builder

# Set the working directory inside the container
WORKDIR /app

# Package versions for Renovate
# renovate: datasource=repology depName=alpine_3_24/gcc versioning=loose
ENV GCC_VERSION="15.2.0-r5"
# renovate: datasource=repology depName=alpine_3_24/musl-dev versioning=loose
ENV MUSL_DEV_VERSION="1.2.6-r3"
# renovate: datasource=repology depName=alpine_3_24/sed versioning=loose
ENV SED_VERSION="4.9-r2"

# Install necessary packages with pinned versions
RUN apk add --no-cache \
    "gcc=${GCC_VERSION}" \
    "musl-dev=${MUSL_DEV_VERSION}" \
    "sed=${SED_VERSION}"

# Copy go.mod and go.sum files
COPY go.mod go.sum ./

# Download dependencies
RUN go mod download

# Pre-compile go-sqlite3 to avoid doing this every time
RUN CGO_ENABLED=1 go build -tags musl -o /dev/null github.com/mattn/go-sqlite3

# Copy the frontend build
COPY --from=frontend /app/dist /app/web-app/dist

# Copy the Go source files
COPY *.go ./
COPY internal ./internal
COPY ocr ./ocr
COPY sanitize ./sanitize

# Import ARGs from top level
ARG VERSION
ARG COMMIT
ARG BUILD_DATE

# Update version information
RUN sed -i \
    -e "s/devVersion/${VERSION}/" \
    -e "s/devBuildDate/${BUILD_DATE}/" \
    -e "s/devCommit/${COMMIT}/" \
    version.go

# Build the binary using caching for both go modules and build cache
RUN CGO_ENABLED=1 GOMAXPROCS=$(nproc) go build -tags musl -o paperless-gpt .

# Stage 3: Create a lightweight image with just the binary
FROM docker.io/alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf

ARG VERSION
ARG COMMIT
ARG BUILD_DATE

LABEL org.opencontainers.image.title="paperless-gpt" \
    org.opencontainers.image.description="AI-powered document metadata and OCR companion for paperless-ngx" \
    org.opencontainers.image.source="https://github.com/ivanzud/paperless-gpt" \
    org.opencontainers.image.version="${VERSION}" \
    org.opencontainers.image.revision="${COMMIT}" \
    org.opencontainers.image.created="${BUILD_DATE}"

ENV GIN_MODE=release

# Install necessary runtime dependencies
RUN apk add --no-cache \
    ca-certificates \
    su-exec

# Set the working directory inside the container
WORKDIR /app/

# Copy the Go binary from the builder stage
COPY --from=builder /app/paperless-gpt .

# Copy the entrypoint script
COPY entrypoint.sh .
RUN chmod +x ./entrypoint.sh

# Copy the prompt templates
COPY default_prompts/ /app/default_prompts/

# Runtime state is prepared by entrypoint.sh. Application code and bundled
# defaults stay root-owned and cannot be replaced by the unprivileged process.
RUN chmod 0555 /app/paperless-gpt /app/entrypoint.sh \
    && chmod -R a-w /app/default_prompts

# Expose the port the app runs on
EXPOSE 8080

# Set the entrypoint
ENTRYPOINT ["./entrypoint.sh"]
