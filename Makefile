IMAGE ?= dt-factory:local

.PHONY: help build smoke lint run shell

help:
	@echo "make build   - docker build -t $(IMAGE) ."
	@echo "make smoke   - prepare-env + verify against the fixture plugin (no LLM, no GitHub)"
	@echo "make lint    - shellcheck all scripts"
	@echo "make run     - docker compose run --rm factory (uses .env)"
	@echo "make shell   - bash inside the factory container"

build:
	docker build -t $(IMAGE) .

smoke: build
	./tests/smoke-test.sh $(IMAGE)

lint:
	docker run --rm -v "$(CURDIR):/mnt" -w /mnt koalaman/shellcheck:stable -x --severity=warning $$(git ls-files '*.sh')

run:
	FACTORY_IMAGE=$(IMAGE) docker compose run --rm factory

shell:
	FACTORY_IMAGE=$(IMAGE) docker compose run --rm factory bash
