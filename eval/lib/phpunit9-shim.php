<?php
/**
 * Makes tests written for PHPUnit 10+ / Magento 2.4.8+ run on PHPUnit 9 / Magento 2.4.7, without
 * changing what they assert:
 *   1. #[DataProvider('x')] is ignored by PHPUnit 9 -> add "@dataProvider x" to the method's docblock
 *      (into the existing docblock, keeping its other annotations, or as a new one).
 *   2. Magento 2.4.7's integration framework sets every test property to null in tearDown -> typed
 *      properties of test classes become nullable (array $x -> ?array $x).
 * Usage: php eval/lib/phpunit9-shim.php <Test directory>      (rewrites files in place, idempotent)
 */

declare(strict_types=1);

$dir = $argv[1] ?? '';
if (!is_dir($dir)) {
    fwrite(STDERR, "usage: phpunit9-shim.php <dir>\n");
    exit(2);
}
$changed = 0;
$it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($dir, FilesystemIterator::SKIP_DOTS));
foreach ($it as $file) {
    if ($file->getExtension() !== 'php') {
        continue;
    }
    $src = file_get_contents($file->getPathname());
    $out = $src;

    // 1. DataProvider attributes -> @dataProvider annotations.
    $out = preg_replace_callback(
        '~(?P<doc>/\*\*(?:(?!\*/).)*?\*/\s*)?(?P<attrs>(?:[ \t]*#\[[^\n]*\]\s*)*?)(?P<indent>[ \t]*)#\[DataProvider\(\s*[\'"](?P<name>\w+)[\'"]\s*\)\]~s',
        static function (array $m): string {
            $annotation = '@dataProvider ' . $m['name'];
            if ($m['doc'] !== '' && str_contains($m['doc'], $annotation)) {
                return $m[0];
            }
            if ($m['doc'] !== '') {
                $doc = preg_replace('~\s*\*/(\s*)$~', "\n" . $m['indent'] . ' * ' . $annotation . "\n" . $m['indent'] . ' */$1', $m['doc'], 1);
                return $doc . $m['attrs'] . $m['indent'] . "#[DataProvider('" . $m['name'] . "')]";
            }
            return $m['attrs'] . $m['indent'] . '/** ' . $annotation . " */\n" . $m['indent'] . "#[DataProvider('" . $m['name'] . "')]";
        },
        $out
    );

    // 2. Typed, non-nullable properties of test classes -> nullable.
    if (preg_match('~class\s+\w+Test\b|extends\s+[\\\\\w]*(TestCase|AbstractController|AbstractBackendController)\b~', $out)) {
        $out = preg_replace(
            '~^(\s*(?:private|protected|public)\s+(?:static\s+)?(?:readonly\s+)?)(?!\?)(?!mixed\b)([\\\\\w]+)(\s+\$\w+)~m',
            '$1?$2$3',
            $out
        );
    }

    if ($out !== $src) {
        file_put_contents($file->getPathname(), $out);
        $changed++;
    }
}
echo "phpunit9-shim: $changed file(s) adapted in $dir\n";
