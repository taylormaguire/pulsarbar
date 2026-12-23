.DEFAULT_GOAL := help
PULSARBAR_GITHUB_OWNER ?= taylormaguire
export PULSARBAR_GITHUB_OWNER
.PHONY: help test test-macos test-desktop test-cli test-raycast test-vscode build-all dists build-macos build-windows build-portable build-linux build-cli build-raycast build-vscode install-cli package-cli web-check web-build security-check release-macos release-windows icons

help:
	@echo "PULSARBAR: apps/macos, apps/desktop, apps/cli, apps/raycast, apps/vscode, website"
	@echo "make test | build-all (or dists)"
	@echo "make build-macos | build-windows | build-portable | build-linux | package-cli | build-raycast | build-vscode"
	@echo "make build-cli | install-cli | web-check | web-build | security-check | icons"
	@echo "Signed builds require credentials on the target OS: release-macos | release-windows"
	@echo "Downloadable local builds and SHA256SUMS are written to root dists/ (excluded from Git)."

test: test-macos test-desktop test-cli test-raycast test-vscode

test-macos:
	./apps/macos/Scripts/test.sh

test-desktop:
	npm test --prefix apps/desktop
	node --test apps/desktop/test/packaging.test.mjs
	cargo test --locked --manifest-path apps/desktop/src-tauri/Cargo.toml

test-cli:
	cargo test --locked --manifest-path apps/cli/Cargo.toml

test-raycast:
	npm test --prefix apps/raycast
	npm run typecheck --prefix apps/raycast

test-vscode:
	npm test --prefix apps/vscode

build-all: build-macos build-windows build-portable build-linux package-cli build-raycast build-vscode
	node apps/desktop/scripts/checksums.mjs dists

dists: build-all

build-raycast:
	node apps/raycast/scripts/package.mjs

build-vscode:
	node apps/vscode/scripts/package.mjs

build-cli:
	cargo build --locked --release --manifest-path apps/cli/Cargo.toml

install-cli:
	cargo install --locked --path apps/cli

package-cli:
	bash apps/cli/package.sh

security-check:
	npm audit --prefix website
	npm audit --prefix apps/desktop
	npm audit --prefix apps/raycast
	cd apps/cli && cargo audit
	cd apps/desktop/src-tauri && cargo audit

build-macos:
	./apps/macos/Scripts/build.sh

build-windows:
	npm run build:windows --prefix apps/desktop

build-portable:
	npm run build:windows:portable --prefix apps/desktop

build-linux:
	npm run build:linux:docker --prefix apps/desktop

release-macos:
	PULSARBAR_MAC_OUTPUT="$(CURDIR)/dists/release" PULSARBAR_DISTS_DIR="$(CURDIR)/dists" ./apps/macos/Scripts/build.sh --distribution
	node apps/desktop/scripts/checksums.mjs dists/release

release-windows:
	npm run build:windows --prefix apps/desktop -- --distribution
	npm run build:windows:portable --prefix apps/desktop -- --distribution

web-check:
	npm test --prefix website
	npm run check --prefix website

web-build:
	npm run build --prefix website

icons:
	cd apps/macos && swift Scripts/generate-icons.swift
	node apps/desktop/scripts/icons.mjs
