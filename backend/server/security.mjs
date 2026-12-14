import { createCipheriv, createDecipheriv, createHash, randomBytes } from "node:crypto";

export class ApiError extends Error {
  constructor(status, code) { super(code); this.status = status; this.code = code; }
}
export function reject(status, code) { throw new ApiError(status, code); }
export const hash = value => createHash("sha256").update(value).digest("hex");
export const newSid = () => randomBytes(32).toString("base64url");
export const uuid = value => typeof value === "string" && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(value);
export const cookieName = "__Host-npos-session";
export const proofCookieName = "__Host-npos-rotation";
export const cookie = (sid, maxAge) => cookieName + "=" + sid + "; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=" + maxAge;
export const proofCookie=(proof,maxAge)=>cookie(proof,maxAge).replace(cookieName+"=",proofCookieName+"=");
export function sessionId(cookies = "", name=cookieName) {
  const ids = cookies.split(";").map(s => s.trim()).filter(s => s.startsWith(name + "="));
  if (ids.length !== 1) return null;
  const sid = ids[0].slice(name.length+1);
  return /^[a-zA-Z0-9_-]{43}$/.test(sid) ? hash(sid) : null;
}
export function tokenVault(keys, active) {
  const keyring = new Map(Object.entries(keys).map(([id, value]) => [id, Buffer.from(value, "base64")]));
  if (!keyring.has(active) || [...keyring.values()].some(k => k.length !== 32)) throw new Error("Konfigurasi keyring sesi tidak valid.");
  const aad = (row, kind) => Buffer.from(JSON.stringify([row.sid_hash,row.subject,row.token_version,row.key_version,kind]));
  return {
    active,
    seal(value,row,kind) {
      const iv=randomBytes(12), cipher=createCipheriv("aes-256-gcm",keyring.get(row.key_version),iv);
      cipher.setAAD(aad(row,kind));
      const body=Buffer.concat([cipher.update(value,"utf8"),cipher.final()]);
      return Buffer.concat([iv,cipher.getAuthTag(),body]);
    },
    open(row,kind) {
      try {
        const box=row[kind+"_box"];
        const decipher=createDecipheriv("aes-256-gcm",keyring.get(row.key_version),box.subarray(0,12));
        decipher.setAAD(aad(row,kind));
        decipher.setAuthTag(box.subarray(12,28));
        return Buffer.concat([decipher.update(box.subarray(28)),decipher.final()]).toString("utf8");
      } catch { reject(503,"SESSION_STORE_UNAVAILABLE"); }
    }
  };
}
export function localLimiter({max=8,sourceMax=max,windowMs=60000,now=Date.now}={}) {
  const counts=new Map();
  return (login,source) => {
    const t=now();
    for (const [key,bucket] of counts) if (bucket.until<=t) counts.delete(key);
    const keys=["login:"+hash(login.trim().toLowerCase()),"source:"+hash(source || "unknown")];
    if (keys.some((key,i)=>(counts.get(key)?.count??0)>=(i===0?max:sourceMax)) || counts.size>=10000) reject(429,"RATE_LIMITED");
    for(const key of keys) {
      const bucket=counts.get(key)??{count:0,until:t+windowMs};
      bucket.count++; counts.set(key,bucket);
    }
  };
}
