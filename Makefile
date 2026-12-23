# SPDX-License-Identifier: Apache-2.0
# Every check lives here. The CI workflow only sets up the environment and
# calls a target, so a run on a laptop matches a run on GitHub.
#
# Run inside the kube-devenv image. Platform values arrive as Make variables:
#   BASE_REF             commit the branch started from; empty skips commit-messages
#   PROVIDERS            providers whose release mirror test-integration builds
#   TF_PLUGIN_CACHE_DIR  where the platform keeps downloaded providers
#   JOBS                 parallel jobs of test-commit (default: the CPUs it may use)
#   WORK                 copy of modules/ and examples/ where validate and tests run.
#                        test-commit makes its own temporary directory and removes it.
#                        A direct `make validate` uses the fixed default, so do not run
#                        two of them at once.
#
# test-commit runs its checks, each module and each test file in parallel,
# and prints the output of one job at a time. For another target, pass -j.

SHELL := bash
.SHELLFLAGS := -eu -o pipefail -c

CHECKS    ?= /usr/share/kube-devenv/checks
MODULES   := $(patsubst %/,%,$(wildcard modules/*/))
DOC_MODULES := $(foreach m,$(MODULES),$(if $(and $(wildcard $(m)/README.md),$(wildcard $(m)/variables.tf)),$(m)))
EXAMPLES  := $(patsubst %/,%,$(wildcard examples/*/))
UNITS     := $(MODULES) $(EXAMPLES)
WORK      ?= /tmp/kube-compute-work
TESTS     := $(wildcard modules/*/tests/*.tftest.hcl)
BOOTSTRAP := modules/node-bootstrap/files/steps
BASE_REF  ?= $(shell git rev-parse --verify --quiet origin/main)
PROVIDERS ?= proxmox aws

# nproc ignores the CPU quota of a container (docker run --cpus), so read the
# cgroup quota first. More jobs than CPUs only adds memory, not speed.
JOBS ?= $(shell read -r quota period </sys/fs/cgroup/cpu.max 2>/dev/null && [ "$$quota" != max ] \
	&& echo $$(( (quota + period - 1) / period )) || nproc)

module_of = $(patsubst %/tests/,%,$(dir $(1)))

# tofu does not create the cache directory itself, so make it at parse time.
ifneq ($(TF_PLUGIN_CACHE_DIR),)
$(shell mkdir -p $(TF_PLUGIN_CACHE_DIR))
export TF_PLUGIN_CACHE_DIR
endif

.PHONY: test-commit test-fast test-integration hooks fmt lint-bootstrap lint-scripts \
	lint-pipelines validate validate-tree tree-checks scan trivyignore-expiry secrets commit-messages \
	docs docs-check work $(DOC_MODULES:%=docs/%) $(DOC_MODULES:%=docs-check/%) $(UNITS:%=init/%) $(UNITS:%=validate/%) $(TESTS:%=test/%)

	lint-pipelines lint-tf validate validate-tree scan trivyignore-expiry secrets commit-messages \
	work $(UNITS:%=tflint/%) $(UNITS:%=init/%) $(UNITS:%=validate/%) $(TESTS:%=test/%)

test-commit:
	work=$$(mktemp -d) && trap 'rm -rf "$$work"' EXIT && \
	$(MAKE) --jobs=$(JOBS) --output-sync=target --no-print-directory WORK="$$work" \
		validate scan test-fast lint-tf docs-check lint-scripts lint-pipelines trivyignore-expiry commit-messages

test-fast: fmt lint-bootstrap secrets

hooks:
	git config core.hooksPath .githooks

fmt:
	tofu fmt -check -recursive

lint-bootstrap:
	cat $(BOOTSTRAP)/*.sh | bash -n
	cat $(BOOTSTRAP)/*.sh | shellcheck -S warning -s bash -

lint-scripts:
	bash -n scripts/*.sh tests/*.sh modules/*/tests/stubs/* .githooks/pre-commit
	shellcheck -S warning scripts/*.sh tests/*.sh modules/*/tests/stubs/* .githooks/pre-commit
	tests/check-trivyignore.sh
	tests/check-description-length.sh
	tests/check-boot-steps.sh

lint-pipelines:
	$(CHECKS)/pipeline-lint.sh .
	tests/check-gitlab-ci.sh

validate: $(UNITS:%=validate/%) $(TESTS:%=test/%)

# The Inputs and Outputs tables of a module README come from its .tf files.
docs: $(DOC_MODULES:%=docs/%)

$(DOC_MODULES:%=docs/%): docs/%:
	terraform-docs --config $(CURDIR)/.terraform-docs.yml $*

docs-check: $(DOC_MODULES:%=docs-check/%)

$(DOC_MODULES:%=docs-check/%): docs-check/%:
	@terraform-docs --config $(CURDIR)/.terraform-docs.yml --output-check $* >/dev/null \
		|| { echo "$*/README.md has stale tables: run make docs"; exit 1; }

# Reads the source tree and needs no init (call_module_type is none in .tflint.hcl).
lint-tf: $(UNITS:%=tflint/%)

$(UNITS:%=tflint/%): tflint/%:
	tflint --config=$(CURDIR)/.tflint.hcl --chdir=$* --format=compact

# tofu init writes .terraform and may edit a lock file, so every init, validate
# and test runs in a copy and the tree stays clean. examples/ reach modules/ by
# a relative path, so both are copied.
work:
	rm -rf $(WORK) && mkdir -p $(WORK)
	tar --exclude=.terraform -cf - modules examples | tar -xf - -C $(WORK)

$(UNITS:%=init/%): init/%: work
	cd $(WORK)/$* && tofu init -backend=false -input=false

$(UNITS:%=validate/%): validate/%: init/%
	cd $(WORK)/$* && tofu validate

# One target per test file, so the files of one module run in parallel too. A module's
# tests/stubs holds stand-ins for the commands that its provisioners call.
.SECONDEXPANSION:
$(TESTS:%=test/%): test/%: init/$$(call module_of,$$*)
	cd $(WORK)/$(call module_of,$*) && PATH="$$PWD/tests/stubs:$$PATH" tofu test -filter=tests/$(notdir $*)

# Scans modules/ only. examples/ hold placeholder calls to those modules, so they add no
# findings of their own. Skips .terraform, which a local tofu init can leave in the tree.
scan:
	trivy config --skip-dirs '**/.terraform' --severity HIGH,CRITICAL --exit-code 1 --ignorefile .trivyignore modules/

trivyignore-expiry:
	scripts/check-trivyignore.sh .trivyignore

secrets:
	$(CHECKS)/secrets.sh .

commit-messages:
	$(CHECKS)/commit-messages.sh "$(BASE_REF)"

# Validates a copy of a release tree, so tofu init cannot add anything (a lock
# file hash for this platform, say) to a tree that is about to be committed.
# The root and every module under modules/ get init, validate and each test file,
# in parallel like `validate`. Any failure fails the target and names the unit.
validate-tree:
	work=$$(mktemp -d) && trap 'rm -rf "$$work"' EXIT && cp -r $(TREE)/. "$$work" && \
	(cd "$$work" && tofu fmt -check -recursive) && \
	$(MAKE) --jobs=$(JOBS) --keep-going --output-sync=target --no-print-directory \
		TREE_WORK="$$work" tree-checks

ifneq ($(TREE_WORK),)
TREE_UNITS := . $(patsubst $(TREE_WORK)/%/,%,$(wildcard $(TREE_WORK)/modules/*/))
TREE_TESTS := $(patsubst $(TREE_WORK)/%,%,$(wildcard $(TREE_WORK)/tests/*.tftest.hcl $(TREE_WORK)/modules/*/tests/*.tftest.hcl))
tree_unit_of = $(if $(filter tests/,$(dir $(1))),.,$(patsubst %/tests/,%,$(dir $(1))))

.PHONY: tree-checks $(TREE_UNITS:%=tree-validate/%) $(TREE_TESTS:%=tree-test/%)

tree-checks: $(TREE_UNITS:%=tree-validate/%) $(TREE_TESTS:%=tree-test/%)

$(TREE_UNITS:%=tree-validate/%): tree-validate/%:
	@cd $(TREE_WORK)/$* && tofu init -backend=false -input=false >/dev/null && tofu validate \
		|| { echo "FAILED: validate in $*"; exit 1; }

# One target per test file, so the files of one module run in parallel too.
$(TREE_TESTS:%=tree-test/%): tree-test/%: tree-validate/$$(call tree_unit_of,$$*)
	@cd $(TREE_WORK)/$(call tree_unit_of,$*) && PATH="$$PWD/tests/stubs:$$PATH" tofu test -filter=tests/$(notdir $*) \
		|| { echo "FAILED: test $*"; exit 1; }
endif

test-integration: $(addprefix mirror-,$(PROVIDERS))

mirror-%:
	rm -rf /tmp/split-$*
	git init -q /tmp/split-$*
	scripts/release-split.sh $* /tmp/split-$* $(CURDIR)
	$(MAKE) validate-tree TREE=/tmp/split-$*
