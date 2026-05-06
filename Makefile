.PHONY: test

NVIM ?= nvim
PLUGIN_ROOT := $(CURDIR)

test:
	$(NVIM) --headless --clean -u tests/minimal_init.lua \
		-c "lua require('runner').run()" \
		-c "qa!"

update-snapshots:
	UPDATE_SNAPSHOTS=1 $(NVIM) --headless --clean -u tests/minimal_init.lua \
		-c "lua require('runner').run()" \
		-c "qa!"
