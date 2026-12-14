<?php
/**
 * Wiring check: does the running Magento actually load what the changed files declare?
 *
 * Runs INSIDE the project's PHP environment, fed on stdin by bin/m2-wiring:
 *     m2 php -- <changed files...> < scripts/wiring-check.php
 * Reads Magento's own config readers (merged XML of ENABLED modules, per area, no cache), so a
 * declaration is reported as wired only if Magento would really load it.
 *
 * Output: one JSON object per line {file, check, status: ok|fail|skip, detail, hint}.
 * Exit: 0 nothing failed, 1 something failed, 2 Magento could not bootstrap, 3 not a Magento install.
 */

declare(strict_types=1);

$files = array_values(array_filter(array_slice($argv, 1), static fn ($f) => $f !== '--'));
if (!is_file('app/bootstrap.php')) {
    exit(3);
}

$results = [];
$emit = static function (string $file, string $check, string $status, string $detail = '', string $hint = '') use (&$results): void {
    $results[] = compact('file', 'check', 'status', 'detail', 'hint');
};

try {
    require 'app/bootstrap.php';
    $om = \Magento\Framework\App\Bootstrap::create(BP, $_SERVER)->getObjectManager();
} catch (\Throwable $e) {
    fwrite(STDERR, 'Magento bootstrap failed: ' . $e->getMessage() . PHP_EOL);
    exit(2);
}

const AREAS = ['global', 'frontend', 'adminhtml', 'webapi_rest', 'webapi_soap', 'graphql', 'crontab'];
$cache = [];
/** Lazily read a config once. */
$read = static function (string $key, callable $reader) use (&$cache) {
    if (!array_key_exists($key, $cache)) {
        $cache[$key] = $reader();
    }
    return $cache[$key];
};
$norm = static fn (?string $class): string => ltrim((string) $class, '\\');
$xml = static function (string $file): ?\DOMXPath {
    $d = new \DOMDocument();
    return @$d->load($file) ? new \DOMXPath($d) : null;
};
$classOk = static function (string $class) use ($norm): bool {
    try {
        return class_exists($norm($class)) || interface_exists($norm($class));
    } catch (\Throwable $e) {
        return false;
    }
};

$moduleList = $om->get(\Magento\Framework\Module\ModuleListInterface::class);
$enableHint = static fn (string $m): string => "module $m is not enabled: m2 bin/magento module:enable $m && m2 bin/magento setup:upgrade (ask the user)";
$upgradeHint = 'run m2 bin/magento setup:upgrade (ask the user)';
$checkedModules = [];

/** Module root of a file (nearest parent with etc/module.xml) and the module name declared there. */
$moduleOf = static function (string $file) use ($xml): ?array {
    for ($dir = dirname($file); $dir !== '.' && $dir !== '/' && $dir !== ''; $dir = dirname($dir)) {
        if (is_file("$dir/etc/module.xml")) {
            $x = $xml("$dir/etc/module.xml");
            $n = $x ? $x->query('//module[@name]')->item(0) : null;
            return $n ? [$dir, $n->getAttribute('name')] : null;
        }
    }
    return null;
};

foreach ($files as $file) {
    if (!is_file($file) || !($mod = $moduleOf($file))) {
        continue;
    }
    [$root, $module] = $mod;
    [$vendor, $name] = array_pad(explode('_', $module, 2), 2, '');
    $rel = substr($file, strlen($root) + 1);

    if (!isset($checkedModules[$module])) {
        $checkedModules[$module] = $moduleList->has($module);
        $emit($root, 'module enabled', $checkedModules[$module] ? 'ok' : 'fail', $module, $checkedModules[$module] ? '' : $enableHint($module));
    }
    if (!$checkedModules[$module]) {
        continue;   // nothing of a disabled module is loaded; one failure says it all
    }

    // etc/[area/]di.xml: plugins and preferences
    if (preg_match('#^etc/(?:([a-z_]+)/)?di\.xml$#', $rel, $a)) {
        $area = $a[1] ?? '' ?: 'global';
        if (!in_array($area, AREAS, true) || !($x = $xml($file))) {
            continue;
        }
        $cfg = $read("di:$area", static fn () => $om->get(\Magento\Framework\ObjectManager\Config\Reader\Dom::class)->read($area));
        foreach ($x->query('//type[@name]/plugin[@name]') as $p) {
            if ($p->getAttribute('disabled') === 'true' || !$p->hasAttribute('type')) {
                continue;
            }
            $type = $norm($p->parentNode->getAttribute('name'));
            $pname = $p->getAttribute('name');
            $inst = $norm($p->getAttribute('type'));
            $got = $norm($cfg[$type]['plugins'][$pname]['instance'] ?? null);
            $label = "plugin $pname on $type ($area)";
            if ($got !== $inst) {
                $emit($file, $label, 'fail', $got === '' ? 'not in the merged DI config' : "merged config has $got (overridden by another module?)", 'check module sequence and a plugin with the same name elsewhere');
            } elseif (!$classOk($inst)) {
                $emit($file, $label, 'fail', "class $inst cannot be autoloaded", 'check namespace / file path');
            } else {
                $emit($file, $label, 'ok', $inst);
            }
        }
        foreach ($x->query('//preference[@for][@type]') as $p) {
            $for = $norm($p->getAttribute('for'));
            $type = $norm($p->getAttribute('type'));
            $got = $norm($cfg['preferences'][$for] ?? null);
            $label = "preference $for ($area)";
            if ($got !== $type) {
                $emit($file, $label, 'fail', $got === '' ? 'not in the merged DI config' : "merged config prefers $got (another module wins: module sequence)", 'check <sequence> in module.xml');
            } elseif (!$classOk($type)) {
                $emit($file, $label, 'fail', "class $type cannot be autoloaded", 'check namespace / file path');
            } else {
                $emit($file, $label, 'ok', $type);
            }
        }
        continue;
    }

    // etc/[area/]events.xml: observers
    if (preg_match('#^etc/(?:([a-z_]+)/)?events\.xml$#', $rel, $a)) {
        $area = $a[1] ?? '' ?: 'global';
        if (!in_array($area, AREAS, true) || !($x = $xml($file))) {
            continue;
        }
        $cfg = $read("events:$area", static fn () => $om->get(\Magento\Framework\Event\Config\Reader::class)->read($area));
        foreach ($x->query('//event[@name]/observer[@name]') as $o) {
            if ($o->getAttribute('disabled') === 'true' || !$o->hasAttribute('instance')) {
                continue;
            }
            $event = strtolower($o->parentNode->getAttribute('name'));
            $oname = $o->getAttribute('name');
            $inst = $norm($o->getAttribute('instance'));
            $got = $norm($cfg[$event][$oname]['instance'] ?? null);
            $label = "observer $oname on $event ($area)";
            if ($got !== $inst) {
                $emit($file, $label, 'fail', $got === '' ? 'not in the merged event config' : "merged config has $got", 'check module sequence / observer name clash');
            } elseif (!$classOk($inst)) {
                $emit($file, $label, 'fail', "class $inst cannot be autoloaded", 'check namespace / file path');
            } else {
                $emit($file, $label, 'ok', $inst);
            }
        }
        continue;
    }

    // etc/<area>/routes.xml
    if (preg_match('#^etc/(frontend|adminhtml)/routes\.xml$#', $rel, $a) && ($x = $xml($file))) {
        $area = $a[1];
        $cfg = $read("routes:$area", static fn () => $om->get(\Magento\Framework\App\Route\Config\Reader::class)->read($area));
        foreach ($x->query('//router[@id]/route[@id]') as $r) {
            $router = $r->parentNode->getAttribute('id');
            $id = $r->getAttribute('id');
            $front = $r->getAttribute('frontName') ?: $id;
            $got = $cfg[$router]['routes'][$id]['frontName'] ?? null;
            $emit($file, "route $id ($area, router $router)", $got === $front ? 'ok' : 'fail', $got === null ? 'not in the merged route config' : "frontName $got", $got === $front ? '' : 'check router id and module sequence');
        }
        continue;
    }

    // etc/webapi.xml
    if ($rel === 'etc/webapi.xml' && ($x = $xml($file))) {
        if (!class_exists(\Magento\Webapi\Model\Config\Reader::class)) {
            $emit($file, 'webapi routes', 'skip', 'Magento_Webapi not available');
            continue;
        }
        $cfg = $read('webapi', static fn () => $om->get(\Magento\Webapi\Model\Config\Reader::class)->read());
        foreach ($x->query('//route[@url][@method]') as $r) {
            $url = $r->getAttribute('url');
            $method = strtoupper($r->getAttribute('method'));
            $ok = isset($cfg['routes'][$url][$method]);
            $emit($file, "webapi $method $url", $ok ? 'ok' : 'fail', $ok ? '' : 'not in the merged webapi config', $ok ? '' : 'check service class/method and ACL resource');
        }
        continue;
    }

    // etc/crontab.xml
    if ($rel === 'etc/crontab.xml' && ($x = $xml($file))) {
        if (!class_exists(\Magento\Cron\Model\Config\Reader\Xml::class)) {
            $emit($file, 'cron jobs', 'skip', 'Magento_Cron not available');
            continue;
        }
        $cfg = $read('cron', static fn () => $om->get(\Magento\Cron\Model\Config\Reader\Xml::class)->read());
        foreach ($x->query('//group[@id]/job[@name]') as $j) {
            $group = $j->parentNode->getAttribute('id');
            $job = $j->getAttribute('name');
            $ok = isset($cfg[$group][$job]);
            $emit($file, "cron job $job (group $group)", $ok ? 'ok' : 'fail', $ok ? ($cfg[$group][$job]['instance'] ?? '') : 'not in the merged cron config');
        }
        continue;
    }

    // etc/queue_consumer.xml
    if ($rel === 'etc/queue_consumer.xml' && ($x = $xml($file))) {
        $readerClass = \Magento\Framework\MessageQueue\Consumer\Config\Xml\Reader::class;
        if (!class_exists($readerClass)) {
            $emit($file, 'queue consumers', 'skip', 'message queue framework not available');
            continue;
        }
        $cfg = $read('consumers', static fn () => $om->get($readerClass)->read());
        foreach ($x->query('//consumer[@name]') as $c) {
            $cname = $c->getAttribute('name');
            $ok = isset($cfg[$cname]);
            $emit($file, "queue consumer $cname", $ok ? 'ok' : 'fail', $ok ? '' : 'not in the merged consumer config');
        }
        continue;
    }

    // etc/schema.graphqls: resolvers
    if ($rel === 'etc/schema.graphqls') {
        $readerClass = \Magento\Framework\GraphQlSchemaStitching\GraphQlReader::class;
        if (!class_exists($readerClass)) {
            $emit($file, 'graphql resolvers', 'skip', 'GraphQL not available');
            continue;
        }
        preg_match_all('#@resolver\s*\(\s*class\s*:\s*"([^"]+)"#', (string) file_get_contents($file), $mm);
        // read() with the default scope: read('graphql') returns nothing. Collect every "resolver" value.
        $resolvers = $read('graphql', static function () use ($om, $readerClass, $norm) {
            $set = [];
            $schemaData = $om->get($readerClass)->read();
            array_walk_recursive($schemaData, static function ($v, $k) use (&$set, $norm) {
                if ($k === 'resolver' && is_string($v)) {
                    $set[$norm($v)] = true;
                }
            });
            return $set;
        });
        foreach (array_unique($mm[1]) as $class) {
            $c = $norm(stripslashes($class));
            if (!isset($resolvers[$c])) {
                $emit($file, "graphql resolver $c", 'fail', 'not in the stitched schema');
            } elseif (!$classOk($c)) {
                $emit($file, "graphql resolver $c", 'fail', "class $c cannot be autoloaded");
            } else {
                $emit($file, "graphql resolver $c", 'ok');
            }
        }
        continue;
    }

    // etc/db_schema.xml: tables and columns exist in the database
    if ($rel === 'etc/db_schema.xml' && ($x = $xml($file))) {
        $resource = $om->get(\Magento\Framework\App\ResourceConnection::class);
        $conn = $resource->getConnection();
        foreach ($x->query('//table[@name]') as $t) {
            if ($t->getAttribute('disabled') === 'true') {
                continue;
            }
            $table = $resource->getTableName($t->getAttribute('name'));
            if (!$conn->isTableExists($table)) {
                $emit($file, "table $table", 'fail', 'missing in the database', $upgradeHint);
                continue;
            }
            $missing = [];
            foreach ($x->query('column[@name]', $t) as $col) {
                if ($col->getAttribute('disabled') !== 'true' && !$conn->tableColumnExists($table, $col->getAttribute('name'))) {
                    $missing[] = $col->getAttribute('name');
                }
            }
            $emit($file, "table $table", $missing ? 'fail' : 'ok', $missing ? 'missing columns: ' . implode(', ', $missing) : '', $missing ? $upgradeHint : '');
        }
        continue;
    }

    // Setup/Patch/{Data,Schema}/*.php: applied?
    if (preg_match('#^Setup/Patch/(Data|Schema)/(.+)\.php$#', $rel, $a)) {
        $class = "$vendor\\$name\\Setup\\Patch\\{$a[1]}\\" . str_replace('/', '\\', $a[2]);
        $applied = $om->get(\Magento\Framework\Setup\Patch\PatchHistory::class)->isApplied($class);
        $emit($file, "patch $class", $applied ? 'ok' : 'fail', $applied ? 'applied' : 'not applied', $applied ? '' : $upgradeHint);
        continue;
    }

    // No runtime check (yet): layout, UI components, templates, system.xml, ACL ...
    if (preg_match('#^(view/.+\.(xml|phtml)|etc/adminhtml/system\.xml|etc/acl\.xml)$#', $rel)) {
        $emit($file, 'no runtime check for this file type', 'skip');
    }
}

foreach ($results as $r) {
    echo json_encode($r, JSON_UNESCAPED_SLASHES), PHP_EOL;
}
exit(in_array('fail', array_column($results, 'status'), true) ? 1 : 0);
