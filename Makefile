.PHONY: test format lint clean setup-plenary

PLENARY_DIR ?= /tmp/plenary.nvim

setup-plenary:
	@if [ ! -d "$(PLENARY_DIR)" ]; then \
		echo "Cloning plenary.nvim..."; \
		git clone --depth=1 https://github.com/nvim-lua/plenary.nvim $(PLENARY_DIR); \
	fi

test: setup-plenary
	PLENARY_DIR=$(PLENARY_DIR) nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "lua require('plenary.test_harness').test_directory('tests/spec', { minimal_init = 'tests/minimal_init.lua' })"

format:
	stylua lua/ tests/

lint:
	selene lua/ tests/

clean:
	rm -rf $(PLENARY_DIR)
