SUBDIRS = bin lib/nolifebar share/nolifebar

# Built only for tests; never installed with the status bar.
check_PROGRAMS = test/io-helper
test_io_helper_SOURCES = test/io-helper.c

.PHONY: test-visual test-visual-update snapshot-record test test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher test-06-module-broker test-07-nvidia test-08-lemonbar test-09-help
check-local: test
test: test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher test-06-module-broker test-07-nvidia test-08-lemonbar test-09-help

EXTRA_DIST = test/01-functions.spec.bash test/02-replacer.spec.bash \
             test/03-modules.spec.bash test/04-multiplexer.spec.bash test/05-launcher.spec.bash \
             test/06-module-broker.spec.bash test/07-nvidia.spec.bash test/08-lemonbar.spec.bash test/09-help.spec.bash \
             test/testlib.bash test/perf-module-broker.bash test/perf-memory.bash test/README.md \
             test/visual/run.bash test/visual/panel.rc test/visual/cava-samples.py \
             test/visual/clicks.bash test/visual/readme-images.bash docs/images \
             test/visual/data test/visual/expected nix/lemonbar-xft-emoji.patch

TEST_ENV = TEST_HELPER="$(abs_builddir)/test/io-helper" \
           MODULE_BROKER_BIN="$(abs_builddir)/bin/nolifebar-module-broker" \
           MULTIPLEXER_BIN="$(abs_builddir)/bin/nolifebar-multiplexer" \
           REPLACER_BIN="$(abs_builddir)/bin/nolifebar-replacer"

test-01-functions: test/io-helper
	$(TEST_ENV) bash $(srcdir)/test/01-functions.spec.bash

test-02-replacer: test/io-helper
	$(MAKE) -C bin nolifebar-replacer
	$(TEST_ENV) bash $(srcdir)/test/02-replacer.spec.bash

test-03-modules: test/io-helper
	$(MAKE) -C bin nolifebar-module-broker
	$(TEST_ENV) bash $(srcdir)/test/03-modules.spec.bash

test-04-multiplexer: test/io-helper
	$(MAKE) -C bin nolifebar-multiplexer
	$(TEST_ENV) bash $(srcdir)/test/04-multiplexer.spec.bash

test-05-launcher: test/io-helper
	$(MAKE) -C bin nolifebar-multiplexer nolifebar-replacer nolifebar-module-broker
	$(TEST_ENV) bash $(srcdir)/test/05-launcher.spec.bash

test-nolifebar-fn-xft:
	$(MAKE) -C bin test-nolifebar-fn-xft

test-06-module-broker: test/io-helper
	$(MAKE) -C bin nolifebar-module-broker
	$(TEST_ENV) bash $(srcdir)/test/06-module-broker.spec.bash

test-07-nvidia: test/io-helper
	$(MAKE) -C bin nolifebar-module-broker
	$(TEST_ENV) bash $(srcdir)/test/07-nvidia.spec.bash

test-08-lemonbar: test/io-helper
	$(MAKE) -C bin nolifebar-multiplexer nolifebar-replacer nolifebar-module-broker
	$(TEST_ENV) bash $(srcdir)/test/08-lemonbar.spec.bash

test-09-help: test/io-helper
	$(TEST_ENV) bash $(srcdir)/test/09-help.spec.bash

# Panel screenshots. Nix pins the fonts and tools, so these are not part of `test`.
NIX_VISUAL = cd $(srcdir) && nix --extra-experimental-features 'nix-command flakes' run .\#test-visual --
test-visual:
	$(NIX_VISUAL) check $(SCENARIOS)

test-visual-update:
	$(NIX_VISUAL) update $(SCENARIOS)

# Records only modules without data; MODULES="network mem" replaces the named ones.
snapshot-record:
	$(MAKE) -C bin
	MODULES="$(MODULES)" DURATION="$(DURATION)" FORCE="$(FORCE)" bash $(srcdir)/test/visual/run.bash record
