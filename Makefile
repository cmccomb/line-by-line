PYTHON ?= python3
SAVER_DIR ?= $(HOME)/Library/Screen Savers
export PYTHON SAVER_DIR

.PHONY: install
install:
	@"$$PYTHON" managed-release.py --install-to "$$SAVER_DIR"
