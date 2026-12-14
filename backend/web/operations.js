const any=(...keys)=>permissions=>permissions.some(p=>keys.some(k=>p===k||k.endsWith(".")&&p.startsWith(k)));
export const modules=[
 ["dashboard","Dashboard",any("dashboard.read.")],["catalog","Master Produk",any("products.read.organization")],
 ["pricing","Harga Regional",any("pricing.read.")],["inventory","Persediaan",any("inventory.read.organization","inventory.read.region","inventory.read.branch","inventory.read.warehouse")],
 ["distribution","Distribusi",any("distribution.read.")],["pos","Kasir",any("pos.checkout.branch")],["shift","Shift",any("shifts.manage.own","shifts.read.")],
 ["sales","Riwayat",any("transactions.read.")],["reports","Laporan",any("reports.read.")],["users","Pengguna & Akses",any("users.manage.organization")],
 ["settings","Pengaturan",any("settings.manage.organization")],["audit","Audit",any("audit.read.organization")]
].map(([id,label,allowed])=>({id,label,allowed}));
const labels={id:"Nomor",name:"Nama",product_name:"Produk",location_name:"Lokasi penerimaan",sku:"SKU",thumbnail:"Gambar",qty:"Jumlah",unit:"Satuan",base:"Harga dasar",regular:"Harga reguler",net:"Neto",gross:"Bruto",discount:"Diskon",tender:"Tunai",change:"Kembalian",amount:"Dibayar",transactions:"Transaksi",units:"Unit",business_date:"Tanggal",branch_name:"Cabang",branch_current:"Cabang saat ini",cashier_name:"Kasir",lot:"Batch",bucket:"Kondisi",quantity:"Saldo",expiry:"Kedaluwarsa",reason:"Alasan",status:"Status",physical:"Penerimaan fisik",discrepancy:"Selisih kiriman",resolution:"Penyelesaian",opened:"Dibuka",closed:"Ditutup",calculated:"Kas terhitung",opening:"Kas awal",difference:"Selisih kas",percent:"Persen",valid_from:"Mulai",valid_until:"Berakhir",version:"Versi",display_name:"Nama tampilan",is_active:"Aktif",action:"Kejadian",at:"Waktu",delta:"Perubahan",scope:"Cakupan",region:"Wilayah",branch:"Cabang",warehouse:"Gudang",location:"Lokasi",product:"Produk",category:"Kategori",batch:"Batch",rotation:"Rotasi",active:"Aktif",role:"Peran",role_key:"Peran",scope_type:"Cakupan",outstanding:"Sisa transit",received:"Diterima",shipped:"Dikirim",lost:"Selisih diakui",allocated:"Alokasi",footer:"Footer struk",actor:"Pelaksana",unit_discount:"Diskon per unit",barcode:"Barcode",age_restricted:"Terbatas usia",rule_id:"Aturan harga",rule_version:"Versi aturan",unit_final:"Harga akhir per unit",from:"Tanggal awal",until:"Tanggal akhir",expected:"Ekspektasi kas",q:"Cari",decision:"Keputusan",source:"Gudang pusat",destination:"Gudang tujuan",auth_subject:"ID identitas Auth",user:"Pengguna",stock:"Layak jual",entity:"Objek",as_of:"Tanggal stok",in_transit:"Dalam transit"};
labels.close_kind="Jenis penutupan";labels.cash_movement="Kas tercatat";
const words={OPERATION_PENDING:"Ada operasi sebelumnya yang belum terkonfirmasi. Periksa statusnya atau ulangi isian yang sama; ID operasi tetap dipakai.",PENDING_STORAGE_UNAVAILABLE:"Identitas operasi tidak dapat disimpan. Permintaan tidak dikirim.",SESSION_REQUIRED:"Silakan masuk.",SESSION_EXPIRED:"Sesi sudah berakhir. Silakan masuk kembali.",SESSION_INVALID:"Sesi tidak valid.",SESSION_REVOKED:"Sesi telah dicabut.",SESSION_REAUTH_REQUIRED:"Pembaruan sesi tidak terkonfirmasi. Silakan masuk kembali.",REFRESH_IN_PROGRESS:"Sesi sedang diperbarui. Coba lagi.",APP_ACCESS_DENIED:"Profil aplikasi tidak tersedia atau nonaktif.",INVALID_CREDENTIALS:"Email atau kata sandi tidak sesuai.",ASSIGNMENT_NOT_AVAILABLE:"Penugasan tidak lagi tersedia.",ACCESS_DENIED:"Akses ditolak.",NETWORK_UNAVAILABLE:"Jaringan tidak tersedia.",SESSION_STORE_UNAVAILABLE:"Penyimpanan sesi belum tersedia.",DATA_API_UNAVAILABLE:"Layanan data belum tersedia.",AUTH_UNAVAILABLE:"Layanan identitas belum tersedia.",RATE_LIMITED:"Terlalu banyak percobaan. Coba lagi nanti.",INSUFFICIENT_STOCK:"Stok layak jual tidak mencukupi.",CONFLICT:"Data berbenturan dengan catatan yang ada.",INVALID_DATA:"Periksa kembali isian.",NOT_FOUND:"Data tidak ditemukan.",DISTRIBUTION_ALLOCATION_STALE:"Stok berubah. Alokasikan ulang sebelum mengirim.",PRICING_RULE_MISSING:"Aturan harga wilayah belum tersedia.",STALE_VIEW:"Konteks ruang kerja telah berubah."};
words.SESSION_PROOF_STALE="Pembaruan sesi sedang diselaraskan. Coba lagi.";
export const explain=code=>words[code]??("Operasi belum dapat diselesaikan ("+(code??"UNKNOWN")+").");
export function el(tag,text){const n=document.createElement(tag);if(text!==undefined&&text!==null)n.textContent=String(text);return n;}
const money=v=>new Intl.NumberFormat("id-ID",{style:"currency",currency:"IDR",maximumFractionDigits:0}).format(v);
const currency=new Set(["net","gross","discount","base","regular","opening","calculated","expected","difference","unit_discount","unit_final","tender","change","amount","cash_movement"]);
const val=(k,v)=>v===null||v===undefined?"—":currency.has(k)?money(v):typeof v==="boolean"?(v?"Ya":"Tidak"):String(v);
function button(name,fn){const b=el("button",name);b.type="button";b.onclick=fn;return b;}
function table(rows,keys,actions){
 if(!rows?.length)return el("p","Belum ada data untuk pilihan ini.");
 const wrapper=el("div"),t=el("table"),head=el("thead"),body=el("tbody"),h=el("tr");wrapper.className="scroll";
 wrapper.tabIndex=0;wrapper.setAttribute("role","region");wrapper.setAttribute("aria-label","Tabel data, gulir horizontal untuk kolom lain");
 for(const k of keys)h.append(el("th",labels[k]??k));if(actions)h.append(el("th","Aksi"));head.append(h);t.append(head,body);
 for(const row of rows){const tr=el("tr");for(const k of keys){const td=el("td");td.append(k==="thumbnail"?picture(row):document.createTextNode(val(k,row[k])));tr.append(td);}if(actions){const td=el("td");td.append(...actions(row));tr.append(td);}body.append(tr);}wrapper.append(t);return wrapper;
}
const choices=(rows,key="id",label="name")=>(rows??[]).map(r=>[r[key],r[label]??r.lot??r[key]]);
async function allProducts(api){const products=[];let offset=0;for(;;){const page=await api("catalog",{limit:100,offset});products.push(...page.products);if(page.products.length<100)return products;offset+=100;}}
const productField=products=>({...f("product","text",products.map(p=>[p.id,p.name+" · "+p.sku])),searchable:true});
const enumChoices=arr=>arr.map(x=>[x,x]);
const jakartaInput=value=>value?new Intl.DateTimeFormat("sv-SE",{timeZone:"Asia/Jakarta",year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",hourCycle:"h23"}).format(new Date(value)).replace(" ","T"):"";
const jakartaTimestamp=value=>new Date(value+"+07:00").toISOString();
const f=(k,type="text",opts,optional=false,label)=>({k,type,opts,optional,label});
function control(field,value){
 const label=el("label",field.label??labels[field.k]??field.k);
 const n=field.opts?el("select"):el("input");n.name=field.k;
 if(field.opts){n.append(new Option("Pilih…",""));for(const [v,t] of field.opts)n.append(new Option(t,v));}
 else{n.type=field.type;if(field.type==="number")n.step=field.k==="percent"?"any":"1";}
 if(field.type==="checkbox"){n.checked=!!value;}else if(value!==null&&value!==undefined)n.value=String(value);
 n.required=!field.optional&&field.type!=="checkbox";
 if(field.searchable&&field.opts){const search=el("input");search.type="search";search.placeholder="Cari produk atau SKU";search.setAttribute("aria-label","Cari pilihan produk");
  search.oninput=()=>{const selected=n.value,query=search.value.trim().toLocaleLowerCase("id-ID");n.replaceChildren(new Option("Pilih…",""));for(const [id,name] of field.opts)if(name.toLocaleLowerCase("id-ID").includes(query)||id===selected)n.append(new Option(name,id));n.value=selected;};label.append(search);}
 label.append(n);return label;
}
function values(form,fields){const r={};for(const field of fields){const n=form.elements.namedItem(field.k);if(!n)continue;
 if(field.type==="checkbox")r[field.k]=n.checked;else if(n.value!=="")r[field.k]=field.type==="number"?Number(n.value):n.value;
 }return r;}
const dialog=document.querySelector("#dialog"),dialogBody=document.querySelector("#dialog-content");
function modal(title,node){dialogBody.replaceChildren(el("h2",title),node);if(!dialog.open)dialog.showModal();}
function inspectAction(env,title,op,fields,defaults,columns){
 return button(title,()=>{
  const form=el("form"),result=el("div"),submit=el("button","Tampilkan"),next=button("Muat berikutnya",()=>load(true));
  const paged=op==="stockLedger"||op==="transferEvents";let offset=0;
  result.setAttribute("aria-live","polite");
  next.hidden=true;form.append(...fields.map(field=>control(field,defaults[field.k])),submit,result,next);
  async function load(more=false){if(!more){offset=0;result.replaceChildren();}submit.disabled=true;next.disabled=true;
   try{const data=await env.api(op,{...defaults,...values(form,fields),...(paged?{offset}:{})});
    if(dialog.open&&env.valid()){const rows=Array.isArray(data)?data:[data];result.append(table(rows,columns));if(paged){offset+=rows.length;next.hidden=rows.length<50;}}}
   catch(error){result.append(el("p",explain(error.code)));next.hidden=true;if(error.status===401||error.status===503)env.report(error);}
   finally{submit.disabled=false;next.disabled=false;}
  }
  form.onsubmit=event=>{event.preventDefault();void load();};
  modal(title,form);
  if(!fields.length)form.requestSubmit();
 });
}
function picture(product){
 const img=el("img");img.alt="";img.width=64;img.height=64;img.loading="lazy";
 img.style.objectFit="cover";img.style.borderRadius="9px";
 img.src=product.thumbnail?"data:image/webp;base64,"+product.thumbnail:"/product.svg";
 img.onerror=()=>{img.onerror=null;img.src="/product.svg";};return img;
}
function editPicture(env,product){
 return button("Gambar",()=>{
  const form=el("form"),input=el("input"),label=el("label","Gambar produk (JPG, PNG, WebP, maksimum 2 MB)"),img=picture(product),save=el("button","Simpan gambar"),error=el("p");
  let thumbnail,key;input.type="file";input.accept="image/jpeg,image/png,image/webp";label.append(input);save.disabled=true;
  input.onchange=async()=>{save.disabled=true;error.textContent="";const file=input.files[0];if(!file)return;
   try{if(file.size>2097152||!["image/jpeg","image/png","image/webp"].includes(file.type))throw Error();
    const bitmap=await createImageBitmap(file);try{if(bitmap.width*bitmap.height>24000000)throw Error();
     const canvas=el("canvas"),scale=Math.min(1,160/Math.max(bitmap.width,bitmap.height));canvas.width=Math.max(1,Math.round(bitmap.width*scale));canvas.height=Math.max(1,Math.round(bitmap.height*scale));
     canvas.getContext("2d").drawImage(bitmap,0,0,canvas.width,canvas.height);const url=canvas.toDataURL("image/webp",.68);if(!url.startsWith("data:image/webp;base64,")||url.length>21355)throw Error();
     thumbnail=url.split(",")[1];key=crypto.randomUUID();img.src=url;save.disabled=false;
    }finally{bitmap.close();}
   }catch{error.textContent="Gambar tidak dapat digunakan. Pilih berkas yang lebih kecil atau format yang didukung."; }};
  form.onsubmit=async e=>{e.preventDefault();save.disabled=true;try{await env.api("image",{id:product.id,thumbnail},"POST",key);dialog.close();await env.reload();}catch(e){save.disabled=false;error.textContent=explain(e.code);}};
  form.append(img,label,save,button("Hapus gambar",()=>{thumbnail=null;key=crypto.randomUUID();img.src="/product.svg";save.disabled=false;}),error);modal("Gambar "+product.name,form);
 });
}
function formAction(env,title,op,fields,defaults={},transform=d=>d,after){
 return button(title,()=>{
  const form=el("form"),grid=el("div"),submit=el("button","Konfirmasi"),error=el("p");grid.className="fields";error.setAttribute("role","alert");
  for(const x of fields)grid.append(control(x,defaults[x.k]));submit.className="primary";form.append(grid,error,submit);
  let key,previous;
  form.onsubmit=async e=>{e.preventDefault();if(submit.disabled)return;submit.disabled=true;
   try{const payload=transform(values(form,fields)),signature=JSON.stringify(payload);if(previous!==signature){key=crypto.randomUUID();previous=signature;}
    const out=await env.api(op,payload,"POST",key);dialog.close();env.message("Berhasil disimpan.");if(after)await after(out);else await env.reload();
   }catch(e){error.textContent=explain(e.code);if([401,403,503].includes(e.status))env.report(e);}finally{submit.disabled=false;}};
  modal(title,form);
 });
}
function supervisorClosureAction(env,row){
 return button("Tutup dengan pendampingan supervisor",async()=>{
  let data;try{data=await env.api("shiftReconciliation",{shift:row.id});}
  catch(error){env.report(error);return;}
  if(!env.valid())return;
  if(!data.can_close_supervisor){env.message("Kasir masih berwenang atau shift sudah ditutup. Muat ulang status shift.");await env.reload();return;}
  const form=el("form"),details=el("div"),physical=control(f("physical","number",null,false,"Kas fisik hasil hitung")),reason=control(f("reason","text",null,false,"Alasan penutupan"));
  const difference=el("p","Masukkan kas fisik untuk melihat selisih."),error=el("p"),actions=el("div"),submit=el("button","Konfirmasi Tutup Shift");
  details.className="card shift-closure-details";actions.className="actions";difference.setAttribute("aria-live","polite");error.setAttribute("role","alert");submit.className="primary";
  details.append(el("p","Kasir: "+data.cashier_name),el("p","Cabang: "+data.branch_name),el("p","Referensi shift: "+data.shift),
   el("p","Dibuka: "+new Date(data.opened).toLocaleString("id-ID",{timeZone:"Asia/Jakarta",dateStyle:"medium",timeStyle:"short"})+" WIB"),
   el("p","Kas awal: "+money(data.opening)),el("p","Kas yang diharapkan: "+money(data.expected)));
  const showDifference=()=>{const raw=physical.querySelector("input").value,amount=Number(raw);difference.textContent=raw!==""&&Number.isSafeInteger(amount)&&amount>=0?
   "Selisih kas: "+money(amount-data.expected):"Masukkan kas fisik untuk melihat selisih.";};
  physical.querySelector("input").min="0";physical.querySelector("input").addEventListener("input",showDifference);
  actions.append(button("Kembali",()=>dialog.close()),submit);form.append(details,physical,reason,difference,error,actions);
  let key,previous;
  form.onsubmit=async event=>{event.preventDefault();if(submit.disabled)return;submit.disabled=true;error.textContent="";
   try{const payload={shift:row.id,...values(form,[f("physical","number"),f("reason")])};
    if(!Number.isSafeInteger(payload.physical)||payload.physical<0){error.textContent="Masukkan kas fisik dalam rupiah bulat nonnegatif.";return;}
    const latest=await env.api("shiftReconciliation",{shift:row.id});
    if(!latest.can_close_supervisor){error.textContent="Kasir kembali berwenang atau shift sudah ditutup. Muat ulang status.";return;}
    if(latest.expected!==data.expected){data=latest;details.lastChild.textContent="Kas yang diharapkan: "+money(data.expected);showDifference();error.textContent="Kas terhitung berubah. Periksa selisih lalu konfirmasi kembali.";return;}
    const signature=JSON.stringify(payload);if(previous!==signature){key=crypto.randomUUID();previous=signature;}
    await env.api("supervisorCloseShift",payload,"POST",key);dialog.close();env.message("Shift ditutup dengan pendampingan supervisor.");await env.reload();
   }catch(e){error.textContent=explain(e.code);if([401,403,503].includes(e.status))env.report(e);}finally{submit.disabled=false;}
  };
  modal("Konfirmasi penutupan shift",form);
 });
}
function distributionRequestAction(env,origins,destinations,products){
 return button("Ajukan permintaan",()=>{
  const form=el("form"),grid=el("div"),lines=el("div"),error=el("p"),submit=el("button","Konfirmasi permintaan");
  grid.className="fields";error.setAttribute("role","alert");submit.className="primary";
  grid.append(control(f("source","text",origins)),control(f("destination","text",destinations)));
  const addLine=()=>{const row=el("div"),remove=button("Hapus item",()=>{if(lines.children.length>1)row.remove();});row.className="fields";
   row.append(control(productField(products)),control(f("qty","number")),remove);lines.append(row);};
  addLine();form.append(grid,el("h3","Item permintaan"),lines,button("Tambah item",addLine),error,submit);
  form.onsubmit=async e=>{e.preventDefault();if(submit.disabled)return;
   const selected=[...lines.children].map(row=>({product:row.querySelector('select[name="product"]').value,qty:Number(row.querySelector('input[name="qty"]').value)}));
   if(selected.some(x=>!x.product||!Number.isSafeInteger(x.qty)||x.qty<=0)||new Set(selected.map(x=>x.product)).size!==selected.length){error.textContent="Pilih produk berbeda dan jumlah positif untuk setiap item.";return;}
   const base=values(form,[f("source"),f("destination")]);submit.disabled=true;
   try{await env.api("request",{...base,lines:selected},"POST");dialog.close();env.message("Permintaan tersimpan.");await env.reload();}
   catch(e){error.textContent=explain(e.code);if([401,403,503].includes(e.status))env.report(e);}finally{submit.disabled=false;}
  };
  modal("Ajukan permintaan stok",form);
 });
}
function csv(rows,keys){
 const escape=v=>{let s=String(v??"");if(/^[\s]*[=+\-@]/.test(s)||/^[\t\r\n]/.test(s))s="'"+s;return '"'+s.replaceAll('"','""')+'"';};
 const data=[keys.map(k=>labels[k]??k),...rows.map(r=>keys.map(k=>r[k]))].map(r=>r.map(escape).join(",")).join("\r\n");
 const url=URL.createObjectURL(new Blob(["\ufeff",data],{type:"text/csv;charset=utf-8"}));const link=el("a");link.href=url;link.download="laporan-penjualan.csv";link.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
}
let cart=new Map(),scopeKey=null;
export function clearPrivateUi(){cart=new Map();scopeKey=null;}
export async function renderModule(id,env){
 const {panel,api,context,scope}=env;
 const signature=context.assignment.assignment_id;if(scopeKey!==signature){cart=new Map();scopeKey=signature;}
 const perms=context.permissions,can=k=>perms.includes(k),bar=el("form"),action=el("div"),out=el("div"),page=el("div");
 bar.className="bar";action.className=page.className="actions";panel.append(bar,action,out,page);
 const filters=[],branches=choices(scope.branches,"branch_id","display_name"),regions=choices(scope.regions,"region_id","display_name"),warehouses=choices(scope.warehouses,"warehouse_id","display_name");
 if(["catalog","pos","sales"].includes(id))filters.push(f("q","search",null,true));
 if(["sales","reports","dashboard"].includes(id))filters.push(f("from","date",null,true),f("until","date",null,true),f("branch","text",branches,true));
 if(id==="inventory")filters.push(f("warehouse","text",warehouses,true));
 if(id==="distribution")filters.push(f("id","search",null,true,"Nomor permintaan"));
 if(id==="pricing")filters.push(f("region","text",regions,true));
 for(const x of filters)bar.append(control(x));if(filters.length)bar.append(el("button","Terapkan"));else bar.hidden=true;
 let offset=0,adjustOffset=0,renderVersion=0,cartObserver;
 if(id==="pos")window.addEventListener("hashchange",()=>cartObserver?.disconnect(),{once:true});
 const reload=async()=>{
  const version=++renderVersion;cartObserver?.disconnect();action.replaceChildren();out.replaceChildren(el("p","Memuat…"));page.replaceChildren();
  const args=values(bar,filters);if(args.from&&args.until&&args.from>args.until){out.replaceChildren(el("p","Tanggal awal melewati tanggal akhir."));return;}
  try{
   const rows=await api(id==="pos"?"catalog":id,{...args,limit:20,offset});if(!env.valid()||version!==renderVersion)return;
   out.replaceChildren();
   const tools={...env,reload};const form=(...args)=>formAction(tools,...args);
   const add=(...nodes)=>action.append(...nodes);
   const pageButtons=(count)=>{if(!offset&&count<20)return;const prev=button("Sebelumnya",()=>{offset=Math.max(0,offset-20);void reload();}),next=button("Berikutnya",()=>{offset+=20;void reload();});prev.disabled=offset===0;next.disabled=count<20;page.append(prev,el("span","Halaman "+(offset/20+1)),next);};
   if(id==="pos"){
    const shift=(await api("shift")).find(x=>!x.closed),layout=el("div"),catalog=el("section"),list=el("div");
    layout.className="pos-layout";catalog.className="pos-catalog";list.className="cards";catalog.append(list);
    for(const p of rows.products){const n=el("article");n.className="card";n.append(picture(p),el("strong",p.name),el("span",money(p.regular)),el("small",p.sku+" · Stok "+p.stock+(p.age_restricted?" · Terbatas usia":"")));
     const plus=button("Tambah",()=>{cart.set(p.id,{product:p.id,name:p.name,qty:(cart.get(p.id)?.qty??0)+1});void reload();});plus.disabled=p.stock<=(cart.get(p.id)?.qty??0);n.append(plus);list.append(n);}
    if(!rows.products.length)list.append(el("p","Produk tidak ditemukan."));
    const card=el("section"),cartTitle=el("h2","Keranjang");card.className="card cart";cartTitle.tabIndex=-1;card.append(cartTitle);
    for(const item of cart.values())card.append(el("span",item.name+" × "+item.qty),button("Kurangi "+item.name,()=>{if(--item.qty<=0)cart.delete(item.product);void reload();}));
    if(!cart.size)card.append(el("p","Keranjang masih kosong."));
    const items=[...cart.values()].map(({product,qty})=>({product,qty}));
    let total="";
    if(items.length){const q=await api("quote",{items:JSON.stringify(items)});total=money(q.net);card.append(el("strong","Total "+total),el("span","Diskon "+money(q.discount)));
     if(shift)card.append(form("Bayar tunai","checkout",[f("tender","number")],{},d=>({...d,items,shift:shift.id}),async result=>{cart.clear();await reload();await receipt(tools,result.id);}));}
    if(!shift)card.append(form("Buka shift","openShift",[f("opening","number")]));
    layout.append(card,catalog);out.append(layout);
    if(items.length){const count=items.reduce((sum,item)=>sum+item.qty,0);const jump=button("Lihat keranjang · "+count+" unit · "+total,()=>{card.scrollIntoView({behavior:"auto",block:"start"});cartTitle.focus({preventScroll:true});});jump.className="pos-cart-jump";jump.hidden=true;out.append(jump);
     cartObserver=new IntersectionObserver(([entry])=>{if(!env.valid()){cartObserver?.disconnect();return;}jump.hidden=entry.isIntersecting;});cartObserver.observe(card);}
    pageButtons(rows.products.length);
   }else if(id==="catalog"){
    const fields=[f("name"),f("sku"),f("barcode","text",null,true),f("category","text",choices(rows.categories)),f("unit"),f("base","number"),f("expiry","text",enumChoices(["required","optional","none"]),false,"Kebijakan kedaluwarsa"),f("age_restricted","checkbox"),f("active","checkbox")];
    if(can("products.manage.organization"))add(form("Tambah kategori","category",[f("name")]),form("Tambah produk","product",fields,{active:true}));
    out.append(table(rows.products,["thumbnail","name","sku","unit","active"],can("products.manage.organization")?r=>[form("Edit "+r.sku,"product",fields,r,d=>({...d,id:r.id})),editPicture(tools,r)]:null));pageButtons(rows.products.length);
    if(can("products.manage.organization"))out.append(el("h2","Kategori"),table(rows.categories,["name"],r=>[form("Ubah nama","category",[f("name")],r,d=>({...d,id:r.id}))]));
   }else if(id==="pricing"){
    const catalog=await api("catalog",{limit:100}),products=await allProducts(api),fields=[f("region","text",regions),f("category","text",choices(catalog.categories)),f("percent","number"),f("valid_from","date"),f("valid_until","date",null,true),f("active","checkbox")];
    add(inspectAction(tools,"Simulator harga","pricePreview",[fields[0],productField(products),f("date","date",null,true,"Tanggal efektif")],{},["name","base","percent","regular","rule_id","rule_version"]));
    if(can("pricing.manage.organization"))add(form("Tambah aturan","price",fields,{active:true}));
    out.append(table(rows,["region","category","percent","valid_from","valid_until","version"],can("pricing.manage.organization")?r=>[form("Edit aturan","price",fields,r,d=>({...d,id:r.id,version:r.version}))]:null));pageButtons(rows.length);
   }else if(id==="inventory"){
    const locations=choices(rows.locations),loc=f("location","text",locations),wh=f("warehouse","text",warehouses),products=await allProducts(api);
    if(can("inventory.locations.manage"))add(form("Tambah lokasi","location",[wh,f("name")]));
    if(can("inventory.open.organization"))add(form("Catat stok awal","opening",[wh,loc,productField(products),f("lot"),f("qty","number"),f("expiry","date",null,true),f("rotation","text",enumChoices(["FEFO","FIFO"])),f("bucket","text",enumChoices(["AVAILABLE","QUARANTINE","DAMAGED","EXPIRED"])),f("unit_discount","number",null,true),f("reason")]));
    const propose=perms.some(x=>x.startsWith("inventory.adjustment.propose."));
    add(inspectAction(tools,"Simulasi alokasi","stockPreview",[wh,productField(products),f("qty","number")],{},["lot","expiry","qty"]));
    out.append(table(rows.balances,["name","lot","expiry","bucket","quantity"],r=>{
     const actions=[inspectAction(tools,"Ledger","stockLedger",[],{warehouse:r.warehouse,batch:r.batch},["at","lot","bucket","delta","actor"])];
     if(propose&&r.bucket!=="IN_TRANSIT")actions.push(form("Usulkan koreksi","propose",[f("qty","number",null,false,"Perubahan (+/−)"),f("reason")],{},d=>({...d,warehouse:r.warehouse,location:r.location,batch:r.batch,bucket:r.bucket})));
     return actions;
    }));
    const adjust=await api("adjustments",{limit:50,offset:adjustOffset});out.append(el("h2","Usulan penyesuaian"),table(adjust,["reason","delta","status"],r=>r.status==="PROPOSED"&&perms.some(x=>x.startsWith("inventory.adjustment.approve."))?[form("Putuskan","approve",[f("decision","text",enumChoices(["APPLIED","REJECTED"]))],{},d=>({...d,id:r.id}))]:[]));
    if(adjustOffset||adjust.length===50){const previous=button("Usulan sebelumnya",()=>{adjustOffset=Math.max(0,adjustOffset-50);void reload();}),next=button("Usulan berikutnya",()=>{adjustOffset+=50;void reload();});previous.disabled=adjustOffset===0;next.disabled=adjust.length<50;out.append(previous,el("span","Halaman usulan "+(adjustOffset/50+1)),next);}pageButtons(rows.balances.length);
   }else if(id==="distribution"){
    const products=await allProducts(api);
    if(can("distribution.request.branch")){
     const origins=choices(await api("supplyOrigins"),"warehouse_id","display_name");
     add(distributionRequestAction(tools,origins,warehouses,products));
    }
    out.append(table(rows,["id","status","physical","discrepancy","resolution"],r=>{
     const buttons=[button("Detail",()=>{const detail=el("div");detail.append(el("h3","Barang diminta"),table(r.requested,["product_name","sku","qty"]),el("h3","Batch dan sisa kiriman"),table(r.lines,["product_name","sku","lot","allocated","shipped","received","outstanding","lost"]));
       for(const receipt of r.receipts??[])detail.append(el("h3","Penerimaan "+new Date(receipt.at).toLocaleString("id-ID",{timeZone:"Asia/Jakarta"})),table(receipt.lines,["product_name","lot","location_name","bucket","qty"]));modal("Detail pengiriman",detail);}),inspectAction(tools,"Riwayat status","transferEvents",[],{id:r.id},["at","action","actor","physical","resolution"])];
     if(can("distribution.approve.organization")&&r.status==="REQUESTED")buttons.push(form("Putuskan","decide",[f("decision","text",enumChoices(["APPROVED","REJECTED"]))],{},d=>({...d,id:r.id})));
     if(can("distribution.allocate.organization")&&["APPROVED","ALLOCATED"].includes(r.status))buttons.push(form(r.status==="ALLOCATED"?"Alokasikan ulang":"Alokasikan","allocate",[],{},()=>({id:r.id})));
     if(can("distribution.dispatch.warehouse")&&r.source===context.assignment.warehouse_id&&r.status==="ALLOCATED")buttons.push(form("Kirim","dispatch",[],{},()=>({id:r.id})));
     if(r.status==="SHIPPED"&&r.resolution==="OPEN"){const lineOptions=(r.lines??[]).filter(l=>l.outstanding>0).map(l=>[l.id,l.product_name+" · "+l.lot+" · sisa "+l.outstanding]);const lines=f("line","text",lineOptions,false,"Barang dan batch");
      if(can("distribution.receive.warehouse")&&r.destination===context.assignment.warehouse_id)buttons.push(button("Terima",async()=>{try{const stock=await api("inventory",{warehouse:r.destination});const locations=choices((stock.locations??[]).filter(l=>l.warehouse===r.destination&&l.active));
        form("Terima","receive",[lines,f("qty","number"),f("location","text",locations),f("bucket","text",enumChoices(["AVAILABLE","QUARANTINE","DAMAGED","EXPIRED"])),f("reason","text",null,true)],{},({reason,...line})=>({id:r.id,reason,lines:[line]})).click();}catch(error){env.report(error);}}));
      if(can("distribution.loss.organization")&&r.discrepancy==="OPEN")buttons.push(form("Rekonsiliasi selisih","reconcile",[lines,f("qty","number"),f("reason")],{},({reason,...line})=>({id:r.id,reason,lines:[line]})));}
     if(can("distribution.loss.organization"))for(const c of r.cases??[])if(!c.resolved_at)buttons.push(form("Selesaikan "+c.bucket+" · "+c.qty,"resolveCondition",[f("reason")],{},d=>({...d,id:r.id,case:c.id})));
     return buttons;}));pageButtons(rows.length);
   }else if(id==="shift"){
    const supervisor=can("shifts.close.supervisor.branch")||can("shifts.close.supervisor.organization");
    const closeEligibility=new Map();if(supervisor)await Promise.all(rows.filter(r=>!r.closed).map(async r=>{
     try{closeEligibility.set(r.id,(await api("shiftReconciliation",{shift:r.id})).can_close_supervisor===true);}
     catch(error){closeEligibility.set(r.id,false);if([401,403,503].includes(error.status))env.report(error);}
    }));
    if(can("shifts.manage.own")&&!rows.some(r=>!r.closed))add(form("Buka shift","openShift",[f("opening","number")]));
   const shiftHint=el("p","Geser tabel ke samping untuk melihat kas dan aksi.");shiftHint.className="scroll-hint";out.append(shiftHint);
    out.append(table(rows,["cashier_name","opened","opening","calculated","closed","close_kind","difference"],r=>{
     if(r.closed)return [];
     if(can("shifts.manage.own"))return [form("Tutup shift · "+money(r.calculated),"closeShift",[f("physical","number",null,false,"Kas fisik")],{},d=>({...d,shift:r.id}))];
     if(!supervisor)return [];
     const actions=[button("Periksa transaksi",async()=>{try{const data=await api("shiftReconciliation",{shift:r.id}),detail=el("div");
      detail.append(el("p","Kasir: "+data.cashier_name),el("p","Saldo awal "+money(data.opening)+" · Kas terhitung "+money(data.expected)),
       el("p","Daftar ini hanya memuat penjualan completed yang tersimpan. Periksa operasi yang belum pasti sebelum membuat transaksi baru."),
       table(data.sales,["at","net","tender","change","cash_movement"]));modal("Rekonsiliasi shift",detail);
     }catch(error){env.report(error);}})];
     if(closeEligibility.get(r.id))actions.push(supervisorClosureAction(tools,r));return actions;
    }));pageButtons(rows.length);
   }else if(["dashboard","sales","reports"].includes(id)){
    if(!("transactions" in rows)){out.append(table([rows],["as_of","physical","in_transit"]));return;}
    out.append(table([rows],["transactions","units","gross","discount","net"]));
    if(id!=="sales"){
     const branchNames=new Map((scope.branches??[]).map(branch=>[branch.branch_id,branch.display_name]));
     const daily=rows.daily.map(row=>({...row,branch_current:branchNames.get(row.branch)??"Cabang tidak tersedia"}));
     out.append(el("p","Rekap memakai nama cabang saat ini. Detail dan struk memakai nama saat transaksi."),el("h2","Rekap per hari dan cabang"),table(daily,["business_date","branch_current","transactions","gross","discount","net"]),el("h2","Rekap produk"),table(rows.products,["sku","name","units","gross","discount","net"]));
     if(id==="reports")add(button("Ekspor CSV harian",()=>csv(daily,["business_date","branch_current","transactions","gross","discount","net"])),button("Ekspor CSV produk",()=>csv(rows.products,["sku","name","units","gross","discount","net"])));}
    out.append(el("h2","Transaksi selesai"),table(rows.sales,["id","branch_name","cashier_name","business_date","net"],r=>[button("Struk",()=>receipt(tools,r.id).catch(env.report))]));pageButtons(rows.sales.length);
   }else if(id==="settings"){
    out.append(el("p",rows?.display_name??"Informasi organisasi belum diisi."),el("p","Zona waktu Asia/Jakarta"),el("p",rows?.footer??""));
    add(form("Ubah pengaturan","settings",[f("name"),f("footer","text",null,true)],{name:rows?.display_name,footer:rows?.footer}));
   }else if(id==="users"){
    add(form("Hubungkan akun Auth","profile",[f("auth_subject"),f("name"),f("active","checkbox")],{active:true}));
    const roles=enumChoices(["REGION_MANAGER","BRANCH_MANAGER","WAREHOUSE_STAFF","CASHIER"]),assignmentFields=[f("role","text",roles),f("region","text",regions,true),f("branch","text",branches,true),f("warehouse","text",warehouses,true),f("from","datetime-local",null,true),f("until","datetime-local",null,true),f("active","checkbox")];
    const assignmentPayload=(d,extra,original={})=>{const type={REGION_MANAGER:"REGION",WAREHOUSE_STAFF:"WAREHOUSE",BRANCH_MANAGER:"BRANCH",CASHIER:"BRANCH"}[d.role];
     const fromChanged=d.from&&d.from!==jakartaInput(original.valid_from);
     const untilChanged=(d.until??"")!==jakartaInput(original.valid_until);
     return {...extra,role:d.role,scope:type,[type.toLowerCase()]:d[type.toLowerCase()],active:d.active,...(fromChanged?{from:jakartaTimestamp(d.from)}:{}),...(untilChanged?{until:d.until?jakartaTimestamp(d.until):null}:{})};};
    out.append(table(rows,["display_name","is_active"],r=>r.user_id===context.profileId||r.assignments?.some(x=>x.role_key==="HQ_ADMIN")?[]:[
     form("Edit pengguna","profile",[f("name"),f("active","checkbox")],{name:r.display_name,active:r.is_active},d=>({...d,id:r.user_id})),
     form("Tambah penugasan","assignment",assignmentFields,{active:true},d=>assignmentPayload(d,{user:r.user_id})),
     ...(r.assignments??[]).map(x=>form("Edit "+x.role_key,"assignment",assignmentFields,{role:x.role_key,region:x.region_id,branch:x.branch_id,warehouse:x.warehouse_id,from:jakartaInput(x.valid_from),until:jakartaInput(x.valid_until),active:x.is_active},d=>assignmentPayload(d,{id:x.assignment_id},x)))
    ]));pageButtons(rows.length);
   }else if(id==="audit"){out.append(table(rows,["at","action","entity","actor"]));pageButtons(rows.length);}
  }catch(e){if(version===renderVersion&&env.valid()){out.replaceChildren(el("p",explain(e.code)));env.report(e);}}
 };
 bar.onsubmit=e=>{e.preventDefault();offset=0;adjustOffset=0;void reload();};await reload();
}
async function receipt(env,id){
 const r=await env.api("receipt",{id});const n=el("article");n.append(el("p",r.branch_name+" · "+r.business_date+" · "+r.cashier_name),table(r.items,["sku","name","qty","base","regular","discount","net"]));
 for(const i of r.items)n.append(el("h3",i.name+" · "+i.rule_id+" v"+i.rule_version),table(i.allocations,["lot","qty","expiry","unit_discount","unit_final"]));
 n.append(table([r.payment],["tender","amount","change"]),el("p",r.footer),button("Cetak struk",()=>window.print()));modal("Struk "+r.id,n);
}
