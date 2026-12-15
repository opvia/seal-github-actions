import * as core from '@actions/core';
import * as glob from '@actions/glob';
import fs from 'node:fs/promises';
import path from 'node:path';
import { getUploadArtifactsInputs } from '../../common/src/github-context.js';

jest.mock('@actions/core');
jest.mock('@actions/github', () => ({
	context: {
		eventName: 'pull_request',
		sha: '0'.repeat(40),
		repo: { owner: 'example', repo: 'example' },
		payload: {
			pull_request: {
				number: 42,
				title: 'Synthetic change',
				head: { ref: 'feature' },
				base: { ref: 'main' },
			},
		},
	},
}));
jest.mock('@actions/glob');
jest.mock('p-limit', () => ({
	__esModule: true,
	default: () => <T>(fn: () => Promise<T>): Promise<T> => fn(),
}));
jest.mock('../../common/src/seal-api.js');

const secretToken = 'synthetic-upload-artifacts-secret-token';
const inputValues: Record<string, string> = {
	seal_api_token: secretToken,
	seal_api_base_url: 'https://seal.example.test/api/',
	seal_template_id: 'template-123',
	seal_system: 'engineering',
	seal_field_name: 'Release Artifact(s)',
	seal_file_type_title: 'GitHub-Artifacts',
	artifact_patterns: 'dist/*.tgz',
};

describe('upload-artifacts token masking and redaction', () => {
	const originalWorkspace = process.env['GITHUB_WORKSPACE'];

	beforeEach(() => {
		jest.clearAllMocks();
		process.env['GITHUB_WORKSPACE'] = '/tmp/synthetic-workspace';
		jest.mocked(core.getInput).mockImplementation(name => inputValues[name] ?? '');
		jest.mocked(glob.create).mockResolvedValue({
			glob: jest.fn().mockResolvedValue([]),
			getSearchPaths: jest.fn().mockReturnValue([]),
			globGenerator: jest.fn(),
		} as unknown as glob.Globber);
	});

	afterAll(() => {
		if (originalWorkspace === undefined) {
			delete process.env['GITHUB_WORKSPACE'];
		} else {
			process.env['GITHUB_WORKSPACE'] = originalWorkspace;
		}
	});

	test('getUploadArtifactsInputs masks sealApiToken via core.setSecret', () => {
		const inputs = getUploadArtifactsInputs();
		expect(core.setSecret).toHaveBeenCalledTimes(1);
		expect(core.setSecret).toHaveBeenCalledWith(secretToken);
		expect(inputs).toEqual({
			sealApiToken: secretToken,
			sealApiBaseUrl: inputValues['seal_api_base_url'],
			sealTemplateId: inputValues['seal_template_id'],
			sealSystem: inputValues['seal_system'],
			fieldName: inputValues['seal_field_name'],
			sealFileTypeTitle: inputValues['seal_file_type_title'],
			artifactPatterns: inputValues['artifact_patterns'],
		});
	});

	test('upload-artifacts masks sealApiToken and strips it from debug input logs', async () => {
		jest.isolateModules(() => {
			require('./index.js');
		});
		await new Promise(resolve => setImmediate(resolve));

		expect(core.setSecret).toHaveBeenCalledWith(secretToken);

		const debugMessages = jest.mocked(core.debug).mock.calls.map(([msg]) => String(msg));
		const inputsLog = debugMessages.find(msg => msg.startsWith('Inputs: '));
		expect(inputsLog).toBeDefined();
		expect(inputsLog).toContain('template-123');
		expect(inputsLog).not.toContain('sealApiToken');
		expect(inputsLog).not.toContain(secretToken);

		const allLoggedMessages = [
			...jest.mocked(core.debug).mock.calls,
			...jest.mocked(core.info).mock.calls,
			...jest.mocked(core.warning).mock.calls,
			...jest.mocked(core.error).mock.calls,
			...jest.mocked(core.setFailed).mock.calls,
		].map(args => args.map(String).join(' '));

		for (const message of allLoggedMessages) {
			expect(message).not.toContain(secretToken);
		}
	});

	test('built upload-artifacts/dist/index.js strips sealApiToken and registers setSecret', async () => {
		const bundlePath = path.resolve(__dirname, '../dist/index.js');
		const bundleSource = await fs.readFile(bundlePath, 'utf8');
		expect(bundleSource).not.toContain('Inputs: ${JSON.stringify(inputs)}');
		expect(bundleSource).toContain('setSecret');
	});
});
