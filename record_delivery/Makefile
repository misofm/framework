.PHONY: test privacy-check verify

test:
	sui move test

privacy-check:
	@set -eu; log=$$(mktemp); trap 'rm -f "$$log"' EXIT; \
	if sui move build --path fixtures/privacy/pack >"$$log" 2>&1; then \
		echo "External witness construction unexpectedly compiled"; exit 1; \
	fi; \
	grep -F "Struct 'record_delivery::delivery::Witness' can only be instantiated within its defining module" "$$log" >/dev/null || { cat "$$log"; exit 1; }; \
	echo "External witness construction rejected"

verify: test privacy-check
