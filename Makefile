SHELL := /bin/bash
REPO_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
TOOLS_IMAGE := neon-packaging-tools:latest
DOCKER_SOCK := /var/run/docker.sock
TMP_DIR := $(REPO_DIR)/build/tmp

# Repo is mounted at its identical host path so integration tests can hand
# host-valid paths to the host Docker daemon via the mounted socket.
define IN_TOOLS
mkdir -p "$(TMP_DIR)/home" && \
docker run --rm \
  -v "$(REPO_DIR):$(REPO_DIR)" -w "$(REPO_DIR)" \
  -v $(DOCKER_SOCK):$(DOCKER_SOCK) \
  --user "$$(id -u):$$(id -g)" \
  --group-add "$$(stat -c %g $(DOCKER_SOCK))" \
  -e TMPDIR="$(TMP_DIR)" -e HOME="$(TMP_DIR)/home" \
  $(TOOLS_IMAGE)
endef

.PHONY: tools-image lint test test-integration

tools-image:
	docker build -t $(TOOLS_IMAGE) -f docker/tools/Dockerfile docker/tools

lint: tools-image
	$(IN_TOOLS) bash -c 'find . -name "*.sh" -not -path "./build/*" -not -path "./.git/*" -not -path "./.superpowers/*" -print0 | xargs -0 -r shellcheck'

test: tools-image
	$(IN_TOOLS) bats tests/unit

TESTS ?= tests/integration

test-integration: tools-image
	@if compgen -G "$(REPO_DIR)/tests/integration/*.bats" >/dev/null; then \
	  $(IN_TOOLS) bats $(TESTS); \
	else echo "no integration tests yet"; fi
