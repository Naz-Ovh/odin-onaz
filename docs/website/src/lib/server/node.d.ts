// Minimal Node types for the server loader. The project has no @types/node dependency.
declare const process: { cwd: () => string };

declare module 'node:fs' {
	export interface Dirent {
		name: string;
		isDirectory: () => boolean;
		isFile: () => boolean;
	}
	export function readFileSync(path: string, encoding: string): string;
	export function existsSync(path: string): boolean;
	export function readdirSync(path: string, options: { withFileTypes: true }): Dirent[];
	export function readdirSync(path: string): string[];
}

declare module 'node:path' {
	export function join(...parts: string[]): string;
}

declare module 'node:url' {
	export function fileURLToPath(url: URL): string;
}
