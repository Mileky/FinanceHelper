FLUTTER ?= ./tool/flutterw

.PHONY: web check
web:
	$(FLUTTER) run -d web-server --no-web-resources-cdn

check:
	$(FLUTTER) analyze
	$(FLUTTER) build web --release --no-web-resources-cdn
