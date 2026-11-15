import {startConfiguredGateway} from './startup.mjs';
// Explicit local-only opt-in; no defaults for quotas, secret creation or file-based key loading.
try {
 const runtime=await startConfiguredGateway(process.env);
 const stop=()=>{void runtime.shutdown().catch(()=>{process.stderr.write('Gateway shutdown incomplete\n');process.exitCode=1;});};
 process.once('SIGTERM',stop);process.once('SIGINT',stop);
} catch { process.stderr.write('Gateway startup refused\n');process.exitCode=1; }
