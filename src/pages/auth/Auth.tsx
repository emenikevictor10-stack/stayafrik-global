import { FormEvent, useEffect, useState } from "react";
import { useNavigate, useSearchParams, useLocation } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { lovable } from "@/integrations/lovable";
import { useAuth } from "@/contexts/AuthContext";
import { useRole, Role } from "@/contexts/RoleContext";
import { toast } from "sonner";
import { Logo } from "@/ui/kit";
import { ChevronLeft, ShieldCheck, User, Briefcase } from "lucide-react";
import { GoogleIcon } from "@/lib/google-icon";
import { Seo } from "@/components/seo/Seo";
import { hasPin } from "@/lib/pin";

const ROLE_KEY = "stay:pending-host-onboarding";
type Method = "email" | "phone";

const Auth = () => {
  const navigate = useNavigate();
  const location = useLocation();
  const [params] = useSearchParams();
  const { setIsNewUser, session } = useAuth();
  const { setRole } = useRole();
  const rawNext = params.get("next");
  const safeNext = rawNext && rawNext.startsWith("/") && !rawNext.startsWith("//") ? rawNext : null;
  const fromPath = safeNext ?? (location.state as { from?: string } | null)?.from ?? null;
  const [chosenRole, setChosenRole] = useState<Role>(() => {
    if (typeof window === "undefined") return "client";
    return window.localStorage.getItem(ROLE_KEY) === "agent" ? "agent" : "client";
  });
  const [method, setMethod] = useState<Method>("email");
  const [isSignUp, setIsSignUp] = useState(false);
  const [email, setEmail] = useState("");
  const [phone, setPhone] = useState("");
  const [name, setName] = useState("");
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  const [awaitingCode, setAwaitingCode] = useState(false);
  const [resetSent, setResetSent] = useState(false);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    const routeByRole = async () => {
      if (!session?.user) return;
      const uid = session.user.id;
      if (!hasPin(uid) && localStorage.getItem(`stay:pin-prompt-skipped:${uid}`) !== "1") localStorage.setItem(`stay:pin-prompt:${uid}`, "1");
      const created = session.user.created_at ? new Date(session.user.created_at).getTime() : 0;
      const isFresh = Date.now() - created < 5 * 60 * 1000;
      const pending = (localStorage.getItem(ROLE_KEY) as Role | null) || null;
      try { localStorage.removeItem(ROLE_KEY); } catch {}
      const { data } = await supabase.from("user_roles").select("role").eq("user_id", uid).order("role", { ascending: false }).limit(1).maybeSingle();
      const r = (data?.role as Role) || pending || "client";
      setRole(r);
      if (isFresh) setIsNewUser(true);
      if (fromPath) return navigate(fromPath, { replace: true });
      if (pending === "agent" && r !== "agent") return navigate("/become-host", { replace: true });
      if (isFresh) return navigate(r === "agent" ? "/become-host" : "/welcome", { replace: true });
      navigate(r === "agent" ? "/listings" : "/explore", { replace: true });
    };
    routeByRole();
  }, [session, navigate, setRole, fromPath, setIsNewUser]);

  const google = async () => {
    const redirectUri = safeNext
      ? `${window.location.origin}${safeNext}`
      : chosenRole === "agent"
        ? `${window.location.origin}/auth?next=%2Fbecome-host`
        : window.location.origin;
    const result = await lovable.auth.signInWithOAuth("google", { redirect_uri: redirectUri });
    if (result.error) toast.error("Google sign-in failed");
  };

  const emailSubmit = async (e: FormEvent) => {
    e.preventDefault(); setBusy(true);
    try {
      if (isSignUp) {
        try { window.localStorage.setItem(ROLE_KEY, chosenRole); } catch {}
        const { data, error } = await supabase.auth.signUp({
          email: email.trim(), password,
          options: {
            emailRedirectTo: `${window.location.origin}/auth${chosenRole === "agent" ? "?next=%2Fbecome-host" : ""}`,
            data: { full_name: name.trim() },
          },
        });
        if (error) throw error;
        if (!data.session) toast.success("Check your email to confirm your account, then sign in.");
        else toast.success("Account created");
      } else {
        try { window.localStorage.removeItem(ROLE_KEY); } catch {}
        const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
        if (error) throw error;
      }
    } catch (err) { toast.error(err instanceof Error ? err.message : "Could not sign in"); }
    finally { setBusy(false); }
  };

  const requestReset = async () => {
    if (!email.trim()) return toast.error("Enter your email address first");
    setBusy(true);
    const { error } = await supabase.auth.resetPasswordForEmail(email.trim(), { redirectTo: `${window.location.origin}/reset-password` });
    setBusy(false);
    if (error) return toast.error(error.message);
    setResetSent(true); toast.success("If an account exists for that email, a reset link is on its way.");
  };

  const requestPhoneCode = async (e: FormEvent) => {
    e.preventDefault();
    const normalized = phone.trim().replace(/[\s()-]/g, "");
    if (!/^\+[1-9]\d{7,14}$/.test(normalized)) return toast.error("Enter your phone in international format, for example +2348012345678.");
    setBusy(true);
    if (isSignUp) {
      try { window.localStorage.setItem(ROLE_KEY, chosenRole); } catch {}
    } else {
      try { window.localStorage.removeItem(ROLE_KEY); } catch {}
    }
    const { error } = await supabase.auth.signInWithOtp({ phone: normalized, options: { shouldCreateUser: isSignUp, data: { full_name: name.trim() } } });
    setBusy(false);
    if (error) return toast.error(error.message);
    setPhone(normalized); setAwaitingCode(true); toast.success("Verification code sent by SMS");
  };

  const verifyPhoneCode = async (e: FormEvent) => {
    e.preventDefault(); setBusy(true);
    const { error } = await supabase.auth.verifyOtp({ phone, token: code.trim(), type: "sms" });
    setBusy(false);
    if (error) return toast.error(error.message);
    toast.success("Phone verified");
  };

  return (
    <main className="min-h-screen bg-background text-foreground px-6 pt-10 pb-12 max-w-md mx-auto flex flex-col">
      <Seo title="Sign in to StayGlobal" description="Sign in or create a StayGlobal account with email, phone, or Google." noindex />
      <button onClick={() => navigate(-1)} aria-label="Go back" className="w-9 h-9 rounded-full bg-card border border-border flex items-center justify-center mb-6"><ChevronLeft className="w-4 h-4" /></button>
      <div className="flex-1 flex flex-col items-center justify-center text-center">
        <Logo className="h-12 mb-5" />
        <h1 className="text-3xl font-extrabold tracking-tight">Welcome to StayGlobal</h1>
        <p className="text-sm text-muted-foreground mt-3 max-w-xs">Sign in or create an account to book stays or list your property.</p>

        <div className="w-full mt-7">
          <p className="text-xs tracking-wide text-muted-foreground font-bold text-left mb-2">Choose your experience</p>
          <div className="grid grid-cols-2 gap-2">
            {(["client", "agent"] as Role[]).map((role) => <button key={role} type="button" onClick={() => setChosenRole(role)} className={`rounded-xl border py-3 px-3 flex flex-col items-center gap-1.5 transition ${chosenRole === role ? "border-primary bg-primary/10 text-primary" : "border-border bg-card text-foreground hover:bg-muted"}`}>
              {role === "client" ? <User className="w-5 h-5" /> : <Briefcase className="w-5 h-5" />}<span className="text-sm font-bold">{role === "client" ? "I'm booking" : "I'm an agent"}</span>
            </button>)}
          </div>
        </div>

        <div className="w-full mt-5 grid grid-cols-2 rounded-xl bg-secondary p-1">
          {(["email", "phone"] as Method[]).map((m) => <button type="button" key={m} onClick={() => { setMethod(m); setAwaitingCode(false); }} className={`rounded-lg py-2.5 text-sm font-semibold ${method === m ? "bg-background shadow-sm" : "text-muted-foreground"}`}>{m === "email" ? "Email" : "Phone"}</button>)}
        </div>

        {method === "email" ? <form onSubmit={emailSubmit} className="w-full mt-4 space-y-3 text-left">
          {isSignUp && <input value={name} onChange={(e) => setName(e.target.value)} placeholder="Full name" autoComplete="name" required className="w-full rounded-xl bg-secondary border border-border px-4 py-3 text-sm" />}
          <input type="email" value={email} onChange={(e) => { setEmail(e.target.value); setResetSent(false); }} placeholder="Email address" autoComplete="email" required className="w-full rounded-xl bg-secondary border border-border px-4 py-3 text-sm" />
          <input type="password" value={password} onChange={(e) => setPassword(e.target.value)} placeholder="Password" autoComplete={isSignUp ? "new-password" : "current-password"} minLength={8} required className="w-full rounded-xl bg-secondary border border-border px-4 py-3 text-sm" />
          {!isSignUp && <button type="button" onClick={requestReset} disabled={busy || resetSent} className="text-xs text-primary font-semibold">{resetSent ? "Reset email requested" : "Forgot password?"}</button>}
          <button disabled={busy} type="submit" className="w-full rounded-xl bg-primary text-primary-foreground py-3.5 text-sm font-bold disabled:opacity-60">{busy ? "Please wait…" : isSignUp ? "Create account" : "Sign in with email"}</button>
          <button type="button" onClick={() => setIsSignUp(!isSignUp)} className="w-full text-sm text-primary font-semibold py-1">{isSignUp ? "Already have an account? Sign in" : "New here? Create an account"}</button>
        </form> : <div className="w-full mt-4">
          {!awaitingCode ? <form onSubmit={requestPhoneCode} className="space-y-3 text-left">
            {isSignUp && <input value={name} onChange={(e) => setName(e.target.value)} placeholder="Full name" autoComplete="name" required className="w-full rounded-xl bg-secondary border border-border px-4 py-3 text-sm" />}
            <input type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="+2348012345678" autoComplete="tel" required className="w-full rounded-xl bg-secondary border border-border px-4 py-3 text-sm" />
            <p className="text-xs text-muted-foreground">Use international format with country code.</p>
            <button disabled={busy} type="submit" className="w-full rounded-xl bg-primary text-primary-foreground py-3.5 text-sm font-bold disabled:opacity-60">{busy ? "Sending…" : "Send SMS code"}</button>
          </form> : <form onSubmit={verifyPhoneCode} className="space-y-3 text-left">
            <p className="text-sm text-muted-foreground">Enter the code sent to {phone}.</p>
            <input inputMode="numeric" autoComplete="one-time-code" value={code} onChange={(e) => setCode(e.target.value)} placeholder="Verification code" required className="w-full rounded-xl bg-secondary border border-border px-4 py-3 text-sm" />
            <button disabled={busy} type="submit" className="w-full rounded-xl bg-primary text-primary-foreground py-3.5 text-sm font-bold disabled:opacity-60">{busy ? "Verifying…" : "Verify and continue"}</button>
            <button type="button" onClick={() => setAwaitingCode(false)} className="w-full text-sm text-primary font-semibold">Change phone number</button>
          </form>}
          <button type="button" onClick={() => { setIsSignUp(!isSignUp); setAwaitingCode(false); }} className="w-full text-sm text-primary font-semibold py-3">{isSignUp ? "Already have an account? Sign in" : "New here? Create an account"}</button>
        </div>}

        <div className="w-full flex items-center gap-3 my-4 text-xs text-muted-foreground"><span className="h-px flex-1 bg-border" />or<span className="h-px flex-1 bg-border" /></div>
        <button onClick={google} className="w-full rounded-xl border border-border bg-card py-3.5 text-sm font-semibold flex items-center justify-center gap-2.5 hover:bg-muted transition"><GoogleIcon className="w-5 h-5" /> Continue with Google</button>
        <div className="mt-5 flex items-center gap-2 text-xs text-muted-foreground"><ShieldCheck className="w-3.5 h-3.5 text-primary" />After signing in, you can set a 4-digit PIN.</div>
        <p className="text-xs text-muted-foreground mt-5 max-w-xs leading-relaxed">By continuing, you agree to our <a href="/terms" className="text-primary font-semibold">Terms</a> and <a href="/privacy-policy" className="text-primary font-semibold">Privacy Policy</a>.</p>
      </div>
    </main>
  );
};

export default Auth;
