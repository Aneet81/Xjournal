import {startJournalService} from './journal-service.mjs'
try {
 const service=await startJournalService(process.env)
 const stop=()=>{void service.shutdown().catch(()=>{process.exitCode=1})}
 process.once('SIGINT',stop);process.once('SIGTERM',stop)
}catch{process.stderr.write('Journal service startup refused\n');process.exitCode=1}
