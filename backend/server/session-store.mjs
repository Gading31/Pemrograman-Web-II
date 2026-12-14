import { randomUUID } from "node:crypto";
import { hash, newSid, reject } from "./security.mjs";

const table="npos_session.sessions";
const live="status='ACTIVE' and least(idle_until,absolute_until)>clock_timestamp()";
const terminal="access_box=null, refresh_box=null, revoked_at=clock_timestamp(), phase='IDLE', owner_id=null, lease_until=null, version=version+1";
const fence="sid_hash=$1 and owner_id=$2 and generation=$3 and version=$4 and " + live + " and lease_until>clock_timestamp()";
const columns="*, clock_timestamp() as db_now";
export class SessionStore {
  constructor(pool,vault) { this.pool=pool; this.vault=vault; }
  async one(sql,params) {
    try { return (await this.pool.query(sql,params)).rows[0]; }
    catch { reject(503,"SESSION_STORE_UNAVAILABLE"); }
  }
  async lockedOne(sql,params) {
    let client;
    try {
      client=await this.pool.connect();
      await client.query("begin");
      // Time-sensitive predicates run only after this row lock has been acquired.
      await client.query(`select sid_hash from ${table} where sid_hash=$1 for update`,[params[0]]);
      const row=(await client.query(sql,params)).rows[0];
      await client.query("commit");
      return row;
    }catch {
      if(client)await client.query("rollback").catch(()=>{});
      reject(503,"SESSION_STORE_UNAVAILABLE");
    }finally {client?.release();}
  }
  async create(subject,tokens) {
    const sid=newSid(), row={sid_hash:hash(sid),subject,key_version:this.vault.active,token_version:1};
    const result=await this.one(`insert into ${table}(sid_hash,subject,key_version,access_box,refresh_box,access_until,idle_until,absolute_until)
      values ($1,$2,$3,$4,$5,to_timestamp($6),clock_timestamp()+interval '30 minutes',clock_timestamp()+interval '8 hours') returning ${columns}`,
      [row.sid_hash,subject,row.key_version,this.vault.seal(tokens.access_token,row,"access"),this.vault.seal(tokens.refresh_token,row,"refresh"),tokens.expires_at]);
    return {sid,row:result};
  }
  async get(id,deliveryHash) {
    if (!id) reject(401,"SESSION_REQUIRED");
    const row=await this.one(`select ${columns} from ${table} where sid_hash=$1`,[id]);
    if (!row) reject(401,"SESSION_REQUIRED");
    if (row.status==="REVOKED") reject(401,"SESSION_REVOKED");
    if (row.revoke_reason==="EXPIRED") reject(401,"SESSION_EXPIRED");
    if (row.status==="REAUTH" || (row.phase==="REQUEST_SENT" && row.lease_until<=row.db_now)) reject(401,"SESSION_REAUTH_REQUIRED");
    if (row.idle_until<=row.db_now || row.absolute_until<=row.db_now) reject(401,"SESSION_EXPIRED");
    // An in-flight request may carry the old proof after a successful refresh.
    // Reject it without revoking the current session or clearing its new cookies.
    if(deliveryHash!==undefined && row.delivery_hash && row.delivery_hash!==deliveryHash) reject(409,"SESSION_PROOF_STALE");
    return row;
  }
  async touch(id) {
    const row=await this.lockedOne(`update ${table} set last_activity=clock_timestamp(),
      idle_until=least(absolute_until,clock_timestamp()+interval '30 minutes')
      where sid_hash=$1 and ${live} and phase='IDLE'
      and last_activity<=clock_timestamp()-interval '60 seconds' returning ${columns}`,[id]);
    if (!row) { const current=await this.get(id);if(current.phase!=="IDLE")reject(409,"REFRESH_IN_PROGRESS");return current; }
    return row;
  }
  async sweep() {
    await this.one(`update ${table} set status='REAUTH',revoke_reason='EXPIRED',${terminal}
      where status='ACTIVE' and least(idle_until,absolute_until)<=clock_timestamp() returning sid_hash`);
    await this.one(`update ${table} set status='REAUTH',revoke_reason='ROTATION_UNCERTAIN',${terminal}
      where status='ACTIVE' and phase='REQUEST_SENT' and lease_until<=clock_timestamp() returning sid_hash`);
    await this.one(`delete from ${table} where status<>'ACTIVE' and revoked_at<clock_timestamp()-interval '30 days' returning sid_hash`);
  }
  async revoke(id) {
    if (!id) return;
    // Lock, capture the previous token and wipe in one statement. Network sign-out follows commit.
    return this.one(`with previous as materialized (select * from ${table} where sid_hash=$1 and status='ACTIVE' for update),
      revoked as (update ${table} s set status='REVOKED',revoke_reason='LOGOUT',${terminal}
        where s.sid_hash=(select sid_hash from previous) returning s.sid_hash)
      select previous.* from previous join revoked using(sid_hash)`,[id]);
  }
  async abandon(id,owner,generation,version) {
    await this.one(`update ${table} set status='REAUTH',revoke_reason='ROTATION_UNCERTAIN',${terminal}
      where sid_hash=$1 and owner_id=$2 and generation=$3 and version=$4 and phase='REQUEST_SENT' and status='ACTIVE' returning sid_hash`,[id,owner,generation,version]);
  }
  async refresh(id,upstream,deliveryHash=null) {
    await this.get(id,deliveryHash).catch(async error=>{
      if(error.code==="SESSION_REAUTH_REQUIRED") await this.one(`update ${table} set status='REAUTH',revoke_reason='LEASE_EXPIRED',${terminal}
        where sid_hash=$1 and status='ACTIVE' and phase='REQUEST_SENT' and lease_until<=clock_timestamp() returning sid_hash`,[id]);
      throw error;
    });
    const owner=randomUUID();
    const acquired=await this.lockedOne(`update ${table} set owner_id=$2,phase='LEASE_ACQUIRED',generation=generation+1,
      version=version+1,lease_until=clock_timestamp()+interval '30 seconds'
      where sid_hash=$1 and ${live} and (delivery_hash is null or delivery_hash=$3) and (phase='IDLE' or (phase='LEASE_ACQUIRED' and lease_until<=clock_timestamp()))
      returning ${columns}`,[id,owner,deliveryHash]);
    if (!acquired) { await this.get(id); reject(409,"REFRESH_IN_PROGRESS"); }
    const args=[id,owner,acquired.generation,acquired.version];
    const oldToken=this.vault.open(acquired,"refresh");
    const sent=await this.lockedOne(`update ${table} set phase='REQUEST_SENT' where ${fence} and phase='LEASE_ACQUIRED' returning sid_hash`,args);
    if (!sent) { await this.get(id); reject(409,"REFRESH_IN_PROGRESS"); }
    try {
      const tokens=await upstream.rotate(oldToken);
      const user=await upstream.user(tokens.access_token);
      if (user.id!==acquired.subject || tokens.user?.id!==user.id) reject(401,"SESSION_REAUTH_REQUIRED");
      const next={...acquired,key_version:this.vault.active,token_version:acquired.token_version+1};
      const delivery=newSid();
      const result=await this.lockedOne(`update ${table} set access_box=$5,refresh_box=$6,access_until=to_timestamp($7),
        token_version=token_version+1,key_version=$8,delivery_hash=$9,version=version+1,phase='IDLE',owner_id=null,lease_until=null
        where ${fence} and phase='REQUEST_SENT' returning ${columns}`,
        [...args,this.vault.seal(tokens.access_token,next,"access"),this.vault.seal(tokens.refresh_token,next,"refresh"),tokens.expires_at,next.key_version,hash(delivery)]);
      if (!result) { await this.get(id); reject(401,"SESSION_REAUTH_REQUIRED"); }
      return {row:result,delivery};
    } catch(error) {
      await this.abandon(...args);
      if (error.code==="SESSION_REVOKED" || error.code==="SESSION_STORE_UNAVAILABLE") throw error;
      reject(401,"SESSION_REAUTH_REQUIRED");
    }
  }
}
