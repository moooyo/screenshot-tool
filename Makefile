.PHONY: build test models app clean

build:
	swift build

test:
	swift test

models:
	./scripts/prepare_models.sh

app:
	./scripts/build_app.sh release

clean:
	swift package clean
	rm -rf dist
