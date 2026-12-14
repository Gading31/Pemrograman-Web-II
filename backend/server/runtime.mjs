import pg from "pg";
import {readFileSync} from "node:fs";
import {tokenVault} from "./security.mjs";
import {SessionStore} from "./session-store.mjs";
import {createUpstream} from "./upstream.mjs";
import {makeHandler} from "./handler.mjs";

export function runtime(env=process.env) {
  const origin=new URL(env.NPOS_ORIGIN);
  if(origin.protocol!=="https:" || origin.origin!==env.NPOS_ORIGIN || origin.username || origin.password) throw Error("Origin HTTPS diperlukan.");
  // Local-only release. A shared atomic login limiter is required before enabling multi-instance operation.
  if(!["localhost","backend.localhost"].includes(origin.hostname) || env.NPOS_STORE_HOST!=="127.0.0.1" ||
    !["http://127.0.0.1:56321","http://127.0.0.1:57321","http://127.0.0.1:62321","http://127.0.0.1:63321","http://127.0.0.1:54321"].includes(env.NPOS_SUPABASE_URL)) throw Error("Profil backend lokal diperlukan.");
  if(!env.NPOS_STORE_PASSWORD) throw Error("Konfigurasi store tidak lengkap.");
  const pool=new pg.Pool({host:env.NPOS_STORE_HOST,port:Number(env.NPOS_STORE_PORT),user:"npos_session_store",database:"postgres",password:env.NPOS_STORE_PASSWORD,
    max:5,connectionTimeoutMillis:3000,idleTimeoutMillis:15000,statement_timeout:4000,application_name:"npos-bff"});
  pool.on("error",()=>{}); // Each request maps its own database error to a safe response.
  const vault=tokenVault(JSON.parse(env.NPOS_KEYRING),env.NPOS_KEY_VERSION);
  const store=new SessionStore(pool,vault),upstream=createUpstream(env.NPOS_SUPABASE_URL,env.NPOS_PUBLIC_KEY);
  return {pool,store,upstream,handler:makeHandler({store,upstream,origin:origin.origin})};
}
export function certificates(env=process.env) {
  return {key:readFileSync(env.NPOS_TLS_KEY),cert:readFileSync(env.NPOS_TLS_CERT),minVersion:"TLSv1.2"};
}
