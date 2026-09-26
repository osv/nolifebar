SUBDIRS = bin lib/nolifebar share/nolifebar

.PHONY: test test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher test-06-module-broker test-07-nvidia

test: test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher test-06-module-broker test-07-nvidia

EXTRA_DIST = test/01-functions.spec.bash test/02-replacer.spec.bash \
             test/03-modules.spec.py test/04-multiplexer.spec.py test/05-launcher.spec.py test/06-module-broker.spec.py test/07-nvidia.spec.py \
             test/module_fixture.py test/perf-module-broker.py

test-01-functions:
	@echo "---> Running tests for lib/functions"
	./test/01-functions.spec.bash

test-02-replacer:
	@echo "---> Running tests for ./bin/nolifebar-replacer"
	./test/02-replacer.spec.bash

test-03-modules:
	$(MAKE) -C bin nolifebar-module-broker
	python3 $(srcdir)/test/03-modules.spec.py

test-04-multiplexer:
	$(MAKE) -C bin nolifebar-multiplexer
	MULTIPLEXER_BIN="$(abs_builddir)/bin/nolifebar-multiplexer" python3 $(srcdir)/test/04-multiplexer.spec.py

test-05-launcher:
	$(MAKE) -C bin nolifebar-multiplexer nolifebar-replacer nolifebar-module-broker
	python3 $(srcdir)/test/05-launcher.spec.py

test-nolifebar-fn-xft:
	$(MAKE) -C bin test-nolifebar-fn-xft

test-06-module-broker:
	$(MAKE) -C bin nolifebar-module-broker
	MODULE_BROKER_BIN="$(abs_builddir)/bin/nolifebar-module-broker" python3 $(srcdir)/test/06-module-broker.spec.py

test-07-nvidia:
	$(MAKE) -C bin nolifebar-module-broker
	MODULE_BROKER_BIN="$(abs_builddir)/bin/nolifebar-module-broker" python3 $(srcdir)/test/07-nvidia.spec.py
