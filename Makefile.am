SUBDIRS = bin lib/nolifebar share/nolifebar

.PHONY: test test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher

test: test-01-functions test-02-replacer test-03-modules test-04-multiplexer test-05-launcher

EXTRA_DIST = test/01-functions.spec.bash test/02-replacer.spec.bash \
             test/03-modules.spec.py test/04-multiplexer.spec.py test/05-launcher.spec.py

test-01-functions:
	@echo "---> Running tests for lib/functions"
	./test/01-functions.spec.bash

test-02-replacer:
	@echo "---> Running tests for ./bin/nolifebar-replacer"
	./test/02-replacer.spec.bash

test-03-modules:
	python3 $(srcdir)/test/03-modules.spec.py

test-04-multiplexer:
	$(MAKE) -C bin nolifebar-multiplexer
	MULTIPLEXER_BIN="$(abs_builddir)/bin/nolifebar-multiplexer" python3 $(srcdir)/test/04-multiplexer.spec.py

test-05-launcher:
	$(MAKE) -C bin nolifebar-multiplexer nolifebar-replacer
	python3 $(srcdir)/test/05-launcher.spec.py

test-nolifebar-fn-xft:
	$(MAKE) -C bin test-nolifebar-fn-xft
