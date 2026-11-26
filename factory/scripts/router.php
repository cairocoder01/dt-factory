<?php
/**
 * Router for PHP's built-in web server.
 *
 * The built-in server ignores .htaccess, so this replicates the WordPress
 * rewrite rules: existing files are served directly and everything else goes
 * through the front controller. DOCUMENT_ROOT is the -t directory passed to
 * `php -S`, since this file lives outside the WordPress root.
 */

$root = rtrim( $_SERVER['DOCUMENT_ROOT'], '/' );
$uri  = urldecode( (string) parse_url( $_SERVER['REQUEST_URI'], PHP_URL_PATH ) );
$path = $root . $uri;

if ( '/' !== $uri && file_exists( $path ) && ! is_dir( $path ) ) {
    return false;
}

// Directory requests such as /wp-admin/ resolve to their index.php.
if ( is_dir( $path ) && file_exists( rtrim( $path, '/' ) . '/index.php' ) ) {
    $_SERVER['SCRIPT_NAME']     = rtrim( $uri, '/' ) . '/index.php';
    $_SERVER['SCRIPT_FILENAME'] = rtrim( $path, '/' ) . '/index.php';
    chdir( rtrim( $path, '/' ) );
    require $_SERVER['SCRIPT_FILENAME'];
    return;
}

$_SERVER['SCRIPT_NAME']     = '/index.php';
$_SERVER['SCRIPT_FILENAME'] = $root . '/index.php';
chdir( $root );
require $root . '/index.php';
