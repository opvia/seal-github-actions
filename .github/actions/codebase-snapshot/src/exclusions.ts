/**
 * Built-in glob patterns always excluded from codebase snapshots to prevent
 * accidentally archiving git credentials (e.g. `.git/config` containing
 * `GITHUB_TOKEN`) or local environment secret files (`.env`, `.env.*`).
 */
export const BUILTIN_EXCLUDE_PATTERNS: readonly string[] = [
	'.git',
	'.git/**',
	'**/.git',
	'**/.git/**',
	'.env',
	'.env.*',
	'**/.env',
	'**/.env.*',
];

/**
 * Merges mandatory built-in sensitive exclusions with caller-supplied
 * whitespace-separated exclude patterns, deduplicating while preserving order.
 */
export function buildExcludePatterns(excludePatternsInput: string): string[] {
	const callerPatterns = (excludePatternsInput ?? '')
		.split(/\s+/)
		.filter((p) => p.length > 0);
	const merged: string[] = [];
	const seen = new Set<string>();
	for (const pattern of [...BUILTIN_EXCLUDE_PATTERNS, ...callerPatterns]) {
		if (!seen.has(pattern)) {
			seen.add(pattern);
			merged.push(pattern);
		}
	}
	return merged;
}
