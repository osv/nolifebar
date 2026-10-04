SUBDIRS = bin lib/nolifebar share/nolifebar

# Built only for tests; never installed with the status bar.
check_PROGRAMS = test/io-helper
test_io_helper_SOURCES = test/io-helper.c

.PHONY: test test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher test-06-module-broker test-07-nvidia
check-local: test
test: test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher test-06-module-broker test-07-nvidia

EXTRA_DIST = test/01-functions.spec.bash test/02-replacer.spec.bash \
             test/03-modules.spec.bash test/04-multiplexer.spec.bash test/05-launcher.spec.bash \
             test/06-module-broker.spec.bash test/07-nvidia.spec.bash \
             test/testlib.bash test/perf-module-broker.bash test/README.md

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
