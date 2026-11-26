<?php
/**
 * Plugin Name: dt-factory Sample Plugin
 * Description: Fixture used by tests/smoke-test.sh to exercise prepare-env.sh and verify.sh.
 * Version:     0.1.0
 * Text Domain: dt-factory-sample
 */

if ( ! defined( 'ABSPATH' ) ) {
    exit;
}

add_action( 'admin_menu', function () {
    add_menu_page(
        __( 'Factory Fixture', 'dt-factory-sample' ),
        __( 'Factory Fixture', 'dt-factory-sample' ),
        'manage_options',
        'factory-fixture',
        function () {
            echo '<div class="wrap"><h1 id="factory-fixture">' . esc_html__( 'Factory fixture OK', 'dt-factory-sample' ) . '</h1></div>';
        }
    );
} );
