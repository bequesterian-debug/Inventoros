import test from 'node:test';
import assert from 'node:assert/strict';
import { isAtOrBelowMinimum, onHandStock, stockStatus, stockValue } from '../../resources/js/lib/productStock.js';

test('product stock displays two decimal places without truncation', () => {
    assert.equal(onHandStock({ stock: '6.75' }), 6.75);
    assert.equal(onHandStock({ effective_stock: '8.25', stock: '99' }), 8.25);
});

test('variant stock sums active fractional quantities', () => {
    const product = { has_variants: true };
    const variants = [{ stock: '1.25' }, { stock: '2.50' }, { stock: '100', is_active: false }];
    assert.equal(onHandStock(product, variants), 3.75);
});

test('fractional stock value uses the full on-hand quantity', () => {
    assert.equal(stockValue({ stock: '2.75', price: '12.50' }), 34.375);
});

test('low-stock status compares fractional stock against whole thresholds', () => {
    assert.equal(isAtOrBelowMinimum('1.99', 2), true);
    assert.equal(isAtOrBelowMinimum('2.01', 2), false);
    assert.equal(stockStatus({ stock: '0.50', min_stock: 1 }), 'low_stock');
});
