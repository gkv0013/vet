import { Component, inject, input, OnInit, signal } from "@angular/core";
import { FormsModule } from "@angular/forms";
import { PreferencesService } from "./preferences.service";
import { ApiService } from "./api.service";
import { OwnerBookingComponent } from "./booking.component";

interface Slot { shift:string;starts:string;doctor:string;minutes:number }
interface Site {
 online?:boolean;zone?:string;last?:string;species?:string[];state?:string;starts?:string;doctor?:string;
 name:string;body:string;day:string;type?:string;expires?:string;currency?:string;
 appointments?:{service:string;starts:string;status:string}[];
 summaries?:{label:string;summary:string}[];
 invoices?:{label:string;due:string;paymentUrl?:string}[];
}

@Component({
 selector:"vet-clinic-public",
 standalone:true,imports:[FormsModule,OwnerBookingComponent],
 styles:[`main{max-width:37rem;padding:clamp(1rem,4vw,3rem);margin:5vh auto}p{white-space:pre-wrap;overflow-wrap:anywhere}form,label{display:grid;gap:.5rem}form{gap:1rem}input,textarea{padding:.8rem;border-radius:.6rem;border:1px solid #91b8ac;font:inherit;min-width:0}`],
 template:`
 <main class="panel" [attr.dir]="rtl()?'rtl':'ltr'">
  @if(site();as page){
   <h1>{{page.name}}</h1>
   <p>{{page.body}}</p>
   @if(page.type==='portal'){
    <h2>{{rtl()?"المواعيد":"Upcoming appointments"}}</h2>
    @for(a of page.appointments;track $index){<p>{{a.service}} · {{a.starts}} · {{a.status}}</p>}
    @empty{<p>{{rtl()?"لا توجد مواعيد قادمة":"No upcoming appointments"}}</p>}
    @if(page.summaries?.length){<h2>{{rtl()?"ملخصات الزيارات":"Shared visit summaries"}}</h2>
     @for(s of page.summaries;track $index){<p><strong>{{s.label}}</strong></p><p>{{s.summary}}</p>}}
    @if(page.invoices?.length){<h2>{{rtl()?"المبالغ المستحقة":"Invoice balances"}}</h2>
     @for(i of page.invoices;track $index){<p>{{i.label}} · {{page.currency}} {{i.due}}
       @if(i.paymentUrl){<a [href]="i.paymentUrl" target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer">{{rtl()?"الدفع عبر الإنترنت":"Pay online"}}</a>}
     </p>}}
    <vet-owner-booking [invitation]="code()" (back)="exit()" />
   }@else if(page.type==="verification"){
    <p>{{page.doctor}} · {{localTime(page.starts)}} · {{page.zone}}</p>
    @if(page.state==="confirmed"){<p role="status">{{rtl()?"تم تأكيد الموعد":"Appointment confirmed."}}</p>}
    @else if(page.state==="review"){<p role="status">{{rtl()?"يرجى التواصل مع العيادة لإكمال الحجز":"Contact the clinic to complete the booking. Your request is with reception."}}</p>}
    @else{
     <p>{{rtl()?"لم يتم حجز الوقت بعد. يرجى تأكيد الطلب خلال عشرين دقيقة.":"This time is still available to others. Confirm within 20 minutes of the request."}}</p>
     <button class="button primary" [disabled]="busy()" (click)="confirmBooking()">{{rtl()?"تأكيد الموعد":"Confirm appointment"}}</button>
    }
   }@else if(done()){
    @if(page.type==="decision"){
      <p role="status">{{rtl()?"تم تسجيل القرار للمراجعة.":"Your decision was recorded for review."}}</p>
    }@else if(chosen){
      <p role="status">{{rtl()?"تحقق من بريدك الإلكتروني لتأكيد الموعد.":"Check your email for a private confirmation link. The time is only booked after confirmation."}}</p>
    }@else{
      <p role="status">{{rtl()?"تم استلام الطلب. انتظر تأكيد العيادة.":"Request received. Wait for the clinic to confirm the appointment."}}</p>
    }
   }@else if(page.type==="decision"){
    <form (ngSubmit)="send()" ngNativeValidate>
     <label>{{rtl()?"القرار":"Your decision"}}
      <select name="decision" [(ngModel)]="decision" required>
       <option value="">—</option><option value="authorized">{{rtl()?"أوافق":"I authorize the described procedure"}}</option>
       <option value="declined">{{rtl()?"أرفض":"I decline"}}</option>
      </select>
     </label>
     <label>{{rtl()?"الاسم الكامل":"Type your full name"}}<input [(ngModel)]="signer" name="signer" required minlength="2" maxlength="100"></label>
     <label><input type="checkbox" name="confirm" required [(ngModel)]="confirm">{{rtl()?"أؤكد قراري وصلاحيتي لاتخاذه.":"I confirm my decision and authority to make it."}}</label>
     <button class="button primary" [disabled]="busy()">{{rtl()?"تسجيل القرار":"Record decision"}}</button>
    </form>
   }@else{
    <h2>{{rtl()?"طلب موعد":"Request an appointment"}}</h2>
    <form (ngSubmit)="send()" ngNativeValidate>
     <label>{{rtl()?"اسم المالك":"Owner name"}}<input name="name" [(ngModel)]="data.name" required maxlength="100"></label>
     <label>{{rtl()?"الهاتف أو البريد الإلكتروني":"Phone or email"}}<input name="contact" [(ngModel)]="data.contact" required maxlength="160" minlength="5"></label>
     <label>{{rtl()?"اسم الحيوان":"Animal name"}}<input name="animal" [(ngModel)]="data.animal" required maxlength="100"></label>
     <label>{{rtl()?"اليوم المفضل":"Preferred day"}}<input type="date" [min]="page.day" name="day" [(ngModel)]="data.day" (ngModelChange)="clearSlots()" required></label>
     @if(page.online){
      <button class="button" type="button" [disabled]="busy()||!data.day||data.day<page.day||data.day>(page.last||'')" (click)="findSlots()">{{rtl()?"عرض المواعيد المتاحة":"View available consultation times"}} · {{page.zone}}</button>
      @if(slots();as options){
       @if(options.length){
        <label>{{rtl()?"للمالك الجديد فقط":"For new owners only"}}
         <select name="slot" [(ngModel)]="chosen" [disabled]="busy()">
          <option [ngValue]="null">{{rtl()?"إرسال طلب إلى الاستقبال":"Send a request to reception"}}</option>
          @for(s of options;track $index){<option [ngValue]="s">{{localTime(s.starts)}} · {{s.doctor}} · {{s.minutes}} {{rtl()?"دقيقة":"min"}}</option>}
         </select>
        </label>
       }@else{<p>{{rtl()?"لا توجد مواعيد. يمكنك إرسال طلب.":"No times available. You can still send a request."}}</p>}
      }
      @if(chosen){
       <p>{{rtl()?"يرجى إدخال بريد إلكتروني صالح لتأكيد الحجز":"Use your email above. We will send a private link to confirm this time."}}</p>
       <label>{{rtl()?"نوع الحيوان":"Species"}}<select name="species" [(ngModel)]="species" required>
        <option value="">—</option>
        @for(name of page.species;track name){<option [value]="name">{{name}}</option>}
       </select></label>
      }
     }
     <label>{{rtl()?"الخدمة المطلوبة":"Requested service"}}<textarea name="reason" rows="3" [(ngModel)]="data.reason" maxlength="400" required></textarea></label>
     <label><input type="checkbox" name="consent" [(ngModel)]="data.consent" required>{{rtl()?"أوافق على تواصل العيادة معي بخصوص هذا الطلب":"The clinic may contact me about this request."}}</label>
     <button class="button primary" [disabled]="busy()">{{chosen?(rtl()?"إرسال رابط التأكيد":"Email confirmation link"):(rtl()?"إرسال الطلب":"Send request")}}</button>
    </form>
   }
  }
  @if(error()){<p class="notice danger" role="alert">{{error()}}</p>}
  <a href="/">{{rtl()?"دخول الموظفين":"Staff sign-in"}}</a>
 </main>`
})
export class ClinicPublicComponent implements OnInit{
 readonly code=input.required<string>();
 private readonly api=inject(ApiService);
 readonly rtl=inject(PreferencesService).rtl;
 readonly site=signal<Site|null>(null);
 readonly done=signal(false);
 readonly busy=signal(false);
 readonly error=signal("");
 readonly slots=signal<Slot[]|null>(null);
 chosen:Slot|null=null;
 species="";
 private generation=0;
 localTime(value?:string){
  return value?new Intl.DateTimeFormat(this.rtl()?"ar":"en",{dateStyle:"medium",timeStyle:"short",timeZone:this.site()?.zone}).format(new Date(value)):"";
 }
 clearSlots(){this.generation++;this.chosen=null;this.slots.set(null);}
 async findSlots(){
  this.clearSlots();
  const seq=this.generation;
  this.busy.set(true);this.error.set("");
  try{
   const res=await this.api.post<{slots:Slot[]}>("/clinic/public",{code:this.code(),action:"slots",day:this.data.day});
   if(seq===this.generation)this.slots.set(res.slots);
  }catch(e){this.error.set(e instanceof Error?e.message:"Unable to check availability.");}
  finally{this.busy.set(false);}
 }
 async confirmBooking(){
  if(this.busy())return;
  this.busy.set(true);this.error.set("");
  try{
   this.site.set(await this.api.post<Site>("/clinic/public",{code:this.code(),action:"confirmBooking",confirm:true}));
  }catch(e){this.error.set(e instanceof Error?e.message:"Unable to confirm.");}
  finally{this.busy.set(false);}
 }
 decision="";
 signer="";
 confirm=false;
 exit(){location.replace("/");}
 data={name:"",contact:"",animal:"",day:"",reason:"",consent:false,key:crypto.randomUUID()};
 async ngOnInit(){
  try{
   const site=await this.api.post<Site>("/clinic/public",{action:"page",code:this.code()});
   this.site.set(site);
   if(site.type==="portal" && site.expires){
    const lifetime=Math.min(300000,Date.parse(site.expires)-Date.now());
    setTimeout(()=>{this.site.set(null);this.error.set(this.rtl()?"انتهت الجلسة":"Session ended. Reopen an active link to continue.");},Math.max(lifetime,0));
   }
  }
  catch{this.error.set(this.rtl()?"هذه الصفحة غير متاحة.":"This page is unavailable. Contact the clinic.");}
 }
 async send(){
  if(this.busy()||this.done())return;
  this.busy.set(true);this.error.set("");
  try{
   const payload=this.site()?.type==="decision"
    ? {action:"decide",signer:this.signer,decision:this.decision,confirm:this.confirm}
    : this.chosen?{action:"reserve",...this.data,species:this.species,shift:this.chosen.shift,starts:this.chosen.starts}
    : {action:"request",...this.data};
   await this.api.post("/clinic/public",{code:this.code(),...payload});
   this.done.set(true);
  }catch(e){this.error.set(e instanceof Error?e.message:"Unable to submit the request.");}
  finally{this.busy.set(false);}
 }
}
