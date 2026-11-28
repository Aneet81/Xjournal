// @ts-ignore shared pure module is covered by the offline Node harness.
import { createHandler } from './core.mjs';
Deno.serve(createHandler({env: (name: string) => Deno.env.get(name)}));
