.PHONY: all build test install uninstall clean

all: build

build:
	@chmod +x scripts/build.sh scripts/install.sh scripts/uninstall.sh
	@./scripts/build.sh

test: build
	@./build/test_nef_core

install: build
	@./scripts/install.sh

uninstall:
	@./scripts/uninstall.sh

clean:
	@rm -rf build
