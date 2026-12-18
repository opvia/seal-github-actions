import { BUILTIN_EXCLUDE_PATTERNS, buildExcludePatterns } from './exclusions.js';

describe('buildExcludePatterns', () => {
	test('always includes built-in .git and .env exclusions even when caller input is empty', () => {
		const patterns = buildExcludePatterns('');
		for (const builtin of BUILTIN_EXCLUDE_PATTERNS) {
			expect(patterns).toContain(builtin);
		}
		expect(patterns).toEqual(expect.arrayContaining([
			'.git/**',
			'**/.git/**',
			'.env',
			'.env.*',
			'**/.env',
			'**/.env.*',
		]));
	});

	test('merges caller patterns with built-in exclusions without duplicates', () => {
		const patterns = buildExcludePatterns('node_modules/** .env dist/**');
		expect(patterns).toContain('node_modules/**');
		expect(patterns).toContain('dist/**');
		expect(patterns.filter((p) => p === '.env')).toHaveLength(1);
	});
});
