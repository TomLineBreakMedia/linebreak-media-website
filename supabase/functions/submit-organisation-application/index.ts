import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "jsr:@supabase/server@^1";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function json(data: unknown, status=200) {
  return new Response(JSON.stringify(data), { status, headers:{...cors,"Content-Type":"application/json"} });
}
function clean(v: unknown, max=2000): string {
  return typeof v === "string" ? v.trim().slice(0,max) : "";
}
function escapeHtml(v: unknown): string {
  return String(v ?? "").replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");
}
function randomToken(): string {
  const b=new Uint8Array(32); crypto.getRandomValues(b);
  let s=""; b.forEach(x=>s+=String.fromCharCode(x));
  return btoa(s).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/g,"");
}
async function hashToken(token:string):Promise<string>{
  const digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(token));
  return Array.from(new Uint8Array(digest)).map(x=>x.toString(16).padStart(2,"0")).join("");
}
async function notifyAdmin(app:any, admin:any) {
  const apiKey=Deno.env.get("RESEND_API_KEY");
  const to=Deno.env.get("BREAKMATCH_ADMIN_EMAIL");
  const adminId=Deno.env.get("BREAKMATCH_ADMIN_USER_ID");
  const site=(Deno.env.get("BREAKMATCH_SITE_URL")||"").replace(/\/$/,"");
  const from=Deno.env.get("RESEND_FROM_EMAIL")||"BREAKMATCH Sports Media <applications@send.breakmatch.media>";
  if(!apiKey||!to||!adminId||!site) throw new Error("Missing BREAKMATCH email configuration");
  const token=randomToken(), tokenHash=await hashToken(token);
  const {error:tokenError}=await admin.from("organisation_application_review_tokens").insert({
    application_id:app.id,admin_user_id:adminId,token_hash:tokenHash,
    expires_at:new Date(Date.now()+7*86400000).toISOString()
  });
  if(tokenError) throw tokenError;
  const row=(label:string,value:string)=>`<tr><td style="padding:9px;border-bottom:1px solid #e1e7ee;color:#68778a"><b>${label}</b></td><td style="padding:9px;border-bottom:1px solid #e1e7ee">${escapeHtml(value||"Not provided")}</td></tr>`;
  const action=(label:string,a:string,color:string)=>`<a href="${site}/organisation-application-review.html#token=${encodeURIComponent(token)}&action=${a}" style="display:inline-block;margin:6px;padding:12px 17px;background:${color};color:white;text-decoration:none;border-radius:5px;font-weight:bold">${label}</a>`;
  const html=`<div style="font-family:Arial;max-width:720px;margin:auto;color:#17283d;line-height:1.5"><div style="background:#071a33;padding:22px;color:white;font-size:23px;font-weight:bold">BREAK<span style="color:#d4a94f">MATCH</span></div><div style="padding:24px"><p style="color:#a17b2c;font-weight:bold">NEW ORGANISATION APPLICATION</p><h1 style="color:#071a33">${escapeHtml(app.organisation_name)}</h1><p>A new organisation has applied to join BREAKMATCH. Review the details below.</p><table style="width:100%;border-collapse:collapse">${row("Organisation type",app.organisation_type)}${row("Website",app.website)}${row("Country",app.country)}${row("Contact name",app.contact_name)}${row("Contact email",app.contact_email)}${row("Contact phone",app.contact_phone)}${row("Description",app.description)}${row("Applicant account",app.applicant_email)}</table><h2 style="color:#071a33">Review application</h2><p>Opening a link does not change the application. You must confirm your decision on the secure review page.</p>${action("Approve and verify","approve","#18794e")}${action("Request more information","request_info","#12365c")}${action("Reject application","reject","#a12c2c")}<p style="font-size:12px;color:#68778a">Links expire after seven days and can only be used once.</p></div></div>`;
  const response=await fetch("https://api.resend.com/emails",{method:"POST",headers:{"Authorization":`Bearer ${apiKey}`,"Content-Type":"application/json"},body:JSON.stringify({from,to:[to],subject:`New BREAKMATCH organisation application – ${app.organisation_name}`,html,text:`New organisation application: ${app.organisation_name}. Review it at ${site}/organisation-application-review.html`})});
  if(!response.ok) throw new Error("Resend delivery failed: "+await response.text());
}
export default { fetch: withSupabase({auth:"publishable"},async(req,ctx)=>{
  if(req.method==="OPTIONS") return new Response("ok",{headers:cors});
  if(req.method!=="POST") return json({error:"Method not allowed"},405);
  try{
    const auth=req.headers.get("Authorization")||"";
    if(!auth.startsWith("Bearer ")) return json({error:"Please sign in before submitting an organisation application."},401);
    const verify=await fetch((Deno.env.get("SUPABASE_URL")||"")+"/auth/v1/user",{headers:{apikey:Deno.env.get("SUPABASE_ANON_KEY")||"",Authorization:auth}});
    if(!verify.ok) return json({error:"Your sign-in session has expired. Please sign in again."},401);
    const user=await verify.json();
    if(!user?.id||!user?.email) return json({error:"A verified BREAKMATCH account is required."},401);
    const body=await req.json();
    if(clean(body.website_trap,200)) return json({success:true});
    const organisation_name=clean(body.organisation_name,180);
    const organisation_type=clean(body.organisation_type,40);
    const website=clean(body.website,500);
    const country=clean(body.country,150);
    const contact_name=clean(body.contact_name,150);
    const contact_email=clean(body.contact_email,254).toLowerCase();
    const contact_phone=clean(body.contact_phone,50);
    const description=clean(body.description,5000);
    const allowed=["publication","sports_club","university","league","agency","sports_organisation","other"];
    if(organisation_name.length<2||!allowed.includes(organisation_type)||!country||!contact_name||!/^\S+@\S+\.\S+$/.test(contact_email)||description.length<20)
      return json({error:"Please complete all required fields and provide a description of at least 20 characters."},400);
    if(website && !/^https?:\/\//i.test(website)) return json({error:"Please enter a full website address beginning https:// or http://."},400);
    const {data:existing,error:existingError}=await ctx.supabaseAdmin.from("organisation_applications").select("id").eq("applicant_user_id",user.id).in("status",["pending","reviewing","info_requested"]).limit(1).maybeSingle();
    if(existingError) throw existingError;
    if(existing) return json({error:"You already have an organisation application awaiting review. Please contact BREAKMATCH if you need to amend it."},409);
    const {data:orgExisting,error:orgError}=await ctx.supabaseAdmin.from("organisation_members").select("id").eq("user_id",user.id).eq("membership_status","active").limit(1).maybeSingle();
    if(orgError) throw orgError;
    if(orgExisting) return json({error:"Your account is already linked to an organisation. Open My Organisations from your dashboard."},409);
    const {data:app,error:insertError}=await ctx.supabaseAdmin.from("organisation_applications").insert({
      applicant_user_id:user.id,organisation_name,organisation_type,website:website||null,country,contact_name,contact_email,contact_phone:contact_phone||null,description,status:"pending"
    }).select("id,applicant_user_id,organisation_name,organisation_type,website,country,contact_name,contact_email,contact_phone,description,created_at").single();
    if(insertError) throw insertError;
    app.applicant_email=user.email;
    try{
      await notifyAdmin(app,ctx.supabaseAdmin);
      await ctx.supabaseAdmin.from("organisation_applications").update({admin_notification_sent_at:new Date().toISOString(),admin_notification_error:null}).eq("id",app.id);
    }catch(mailError){
      console.error("Organisation application saved; admin email failed",mailError);
      await ctx.supabaseAdmin.from("organisation_applications").update({admin_notification_error:String(mailError).slice(0,1000)}).eq("id",app.id);
    }
    return json({success:true,application_id:app.id,message:"Your organisation application has been received. BREAKMATCH will review it and contact you by email."});
  }catch(error){
    console.error("Organisation application submission failed",error);
    return json({error:"We could not submit your application. Please try again later."},500);
  }
})};
