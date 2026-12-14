# Acceptance check, run from the project root after the run. Exit 0 = the ticket is solved.
# Available: $M2 (bin/m2 of the plugin), $BASE (base commit), $HARNESS (plugin dir).
# Prefer behaviour over code shape, e.g.:
#   "$M2" bin/magento dev:di:info 'Magento\Quote\Model\QuoteManagement' | grep -q 'Vendor\\Module\\Plugin\\Foo'
#   "$M2" vendor/bin/phpunit -c dev/tests/unit/phpunit.xml.dist app/code/Vendor/Module/Test/Unit/HiddenTest.php
#   "$M2" php -r '...'          # call the changed service and assert the result
exit 1
