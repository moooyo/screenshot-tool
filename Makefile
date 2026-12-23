.PHONY: build test models app install clean

build:
	swift build

test:
	swift test

models:
	./scripts/prepare_models.sh

app:
	./scripts/build_app.sh release

install: app
	pkill -x WeSnap 2>/dev/null || true
	rm -rf /Applications/WeSnap.app
	ditto dist/WeSnap.app /Applications/WeSnap.app
	rm -rf dist
	open /Applications/WeSnap.app

clean:
	swift package clean
	rm -rf dist
