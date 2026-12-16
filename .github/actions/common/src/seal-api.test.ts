import * as core from '@actions/core';
import axios from 'axios';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import {
	addEntityToChangeSet,
	createApiConfig,
	getSealEntityChangeSetIndex,
	normalizeApiUrl,
	uploadSealFile,
} from './seal-api.js';

jest.mock('@actions/core');
jest.mock('axios');

const mockedAxios = axios as jest.MockedFunction<typeof axios>;

describe('seal-api transport security', () => {
	beforeEach(() => {
		jest.clearAllMocks();
	});

	describe('normalizeApiUrl', () => {
		test('accepts valid https URLs and appends a trailing slash', () => {
			expect(normalizeApiUrl('https://us.backend.seal.run/api')).toBe('https://us.backend.seal.run/api/');
			expect(normalizeApiUrl('https://us.backend.seal.run/api/')).toBe('https://us.backend.seal.run/api/');
			expect(normalizeApiUrl('  https://127.0.0.1:8443/api  ')).toBe('https://127.0.0.1:8443/api/');
		});

		test.each([
			'http://us.backend.seal.run/api',
			'http://127.0.0.1:8080/api',
			'ftp://us.backend.seal.run/api',
			'https://user:pass@us.backend.seal.run/api',
			'https://us.backend.seal.run/api?foo=bar',
			'https://us.backend.seal.run/api#frag',
			'not-a-url',
			'',
		])('rejects insecure or malformed base URL: %s', (badUrl) => {
			expect(() => normalizeApiUrl(badUrl)).toThrow();
		});
	});

	describe('createApiConfig', () => {
		test('sets maxRedirects: 0 and trims Bearer token', () => {
			const cfg = createApiConfig('  tok-123  ');
			expect(cfg.maxRedirects).toBe(0);
			expect(cfg.headers?.Authorization).toBe('Bearer tok-123');
		});

		test('throws when token is missing', () => {
			expect(() => createApiConfig('')).toThrow('Seal API token is required.');
		});
	});

	describe('redirect & HTTPS enforcement on API calls', () => {
		test('getSealEntityChangeSetIndex rejects http:// URLs before calling axios', async () => {
			await expect(
				getSealEntityChangeSetIndex('http://us.backend.seal.run/api', 'tok', 'ent-1'),
			).rejects.toThrow('https://');
			expect(mockedAxios).not.toHaveBeenCalled();
		});

		test('addEntityToChangeSet passes maxRedirects: 0 and fails on 3xx redirect status', async () => {
			mockedAxios.mockResolvedValueOnce({
				status: 302,
				statusText: 'Found',
				data: {},
			} as never);

			await expect(
				addEntityToChangeSet('https://us.backend.seal.run/api', 'tok', 'ent-1', 'CS-1'),
			).rejects.toThrow('API Error: 302');

			expect(mockedAxios).toHaveBeenCalledWith(
				expect.objectContaining({
					maxRedirects: 0,
					url: 'https://us.backend.seal.run/api/entities/ent-1/add-to-change-set',
				}),
			);
			expect(core.error).toHaveBeenCalled();
		});

		test('uploadSealFile rejects http:// URLs and passes redirect: error to fetch', async () => {
			const dir = await mkdtemp(path.join(os.tmpdir(), 'seal-api-test-'));
			const file = path.join(dir, 'sample.txt');
			await writeFile(file, 'hello seal');
			const fetchSpy = jest.spyOn(globalThis, 'fetch');

			try {
				await expect(
					uploadSealFile('http://us.backend.seal.run/api', 'tok', file, 'sample.txt', 'Artifact'),
				).rejects.toThrow('https://');
				expect(fetchSpy).not.toHaveBeenCalled();

				fetchSpy.mockResolvedValueOnce(new Response(JSON.stringify({ id: 'file-123' }), { status: 201 }));
				const id = await uploadSealFile(
					'https://us.backend.seal.run/api',
					'tok',
					file,
					'sample.txt',
					'Artifact',
				);
				expect(id).toBe('file-123');
				expect(fetchSpy).toHaveBeenCalledWith(
					expect.stringMatching(/^https:\/\/us\.backend\.seal\.run\/api\/files\?/),
					expect.objectContaining({
						method: 'POST',
						redirect: 'error',
					}),
				);
			} finally {
				fetchSpy.mockRestore();
				await rm(dir, { recursive: true, force: true });
			}
		});
	});
});
