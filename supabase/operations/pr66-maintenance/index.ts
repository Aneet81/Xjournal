import {maintenanceResponse} from './handler.mjs'

// Deploy only to the three approved AI entry points, with gateway JWT checking ON.
// Never deploy to Auth, journal sync, HWMT, embeddings or an unrelated function.
Deno.serve(maintenanceResponse)
