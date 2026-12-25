import { createFileRoute, useNavigate } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { useServerFn } from "@tanstack/react-start";
import { supabase } from "@/lib/db";
import { setupFirstOwner } from "@/lib/users-admin.functions";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Card } from "@/components/ui/card";
import { toast } from "sonner";
import { Wheat } from "lucide-react";
import { LanguageSwitcher } from "@/components/language-switcher";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/auth")({
  head: () => ({
    meta: [
      { title: "Sign in — Rice Mill Operations" },
      {
        name: "description",
        content: "Sign in to Rice Mill Operations to manage intake, production, stock, sales and accounts.",
      },
      { property: "og:title", content: "Sign in — Rice Mill Operations" },
      {
        property: "og:description",
        content: "Sign in to Rice Mill Operations to manage intake, production, stock, sales and accounts.",
      },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: AuthPage,
});

function toEmail(username: string) {
  const value = username.trim();
  return value.includes("@") ? value : `${value.toLowerCase()}@mill.local`;
}

async function routeAfterLogin(navigate: ReturnType<typeof useNavigate>, t: (text: string) => string) {
  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser();
  if (userError || !user) {
    toast.error(t("Unable to verify your sign-in. Please try again."));
    return;
  }

  const { data: roles, error: rolesError } = await supabase
    .from("user_roles")
    .select("role")
    .eq("user_id", user.id);
  if (rolesError) {
    toast.error(t("Unable to load your assigned role. Please try again or contact the Owner."));
    return;
  }
  if (!roles?.length) {
    await supabase.auth.signOut();
    toast.error(t("No role is assigned to this account. Ask the Owner to update it."));
    return;
  }

  localStorage.removeItem("mill.activeRole");
  await navigate({ to: "/dashboard" });
}

function AuthPage() {
  const navigate = useNavigate();
  const { t } = useLanguage();
  const [loading, setLoading] = useState(false);
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [fullName, setFullName] = useState("");
  // null until we know whether the mill already has an Owner account.
  const [needsOwner, setNeedsOwner] = useState<boolean | null>(null);
  const createOwner = useServerFn(setupFirstOwner);

  useEffect(() => {
    let cancelled = false;
    void supabase
      .rpc("owner_exists")
      .then(({ data, error }: { data: boolean | null; error: unknown }) => {
      if (cancelled) return;
      setNeedsOwner(error ? false : data === false);
    });
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    let cancelled = false;
    void supabase.auth.getSession().then(({ data, error }: { data: { session: unknown }; error: unknown }) => {
      if (cancelled) return;
      if (error) {
        toast.error(t("Unable to check your sign-in. Please refresh and try again."));
        return;
      }
      if (data.session) void routeAfterLogin(navigate, t);
    });
    return () => {
      cancelled = true;
    };
  }, [navigate, t]);

  async function handleSignIn(event: React.FormEvent) {
    event.preventDefault();
    setLoading(true);
    const { error } = await supabase.auth.signInWithPassword({
      email: toEmail(username),
      password,
    });
    if (error) {
      toast.error(t(error.message));
      setLoading(false);
      return;
    }

    await routeAfterLogin(navigate, t);
    setLoading(false);
  }

  async function handleSetup(event: React.FormEvent) {
    event.preventDefault();
    setLoading(true);
    try {
      await createOwner({ data: { email: username, password, full_name: fullName } });
      const { error } = await supabase.auth.signInWithPassword({
        email: toEmail(username),
        password,
      });
      if (error) throw error;
      setNeedsOwner(false);
      await routeAfterLogin(navigate, t);
    } catch (error) {
      toast.error(t(error instanceof Error ? error.message : "Could not create the Owner account"));
      const { data } = await supabase.rpc("owner_exists");
      if (data === true) setNeedsOwner(false);
    } finally {
      setLoading(false);
    }
  }

  if (needsOwner) {
    return (
      <div className="min-h-screen bg-background">
        <header className="flex items-center gap-3 border-b border-border px-6 py-4">
          <div className="grid h-9 w-9 place-items-center rounded-lg bg-primary text-primary-foreground">
            <Wheat className="h-4 w-4" />
          </div>
          <div>
            <div className="font-semibold">{t("Rice Mill Operations")}</div>
            <div className="text-[10px] font-mono uppercase tracking-wider text-muted-foreground">
              {t("FIRST-TIME SETUP")}
            </div>
          </div>
          <div className="ml-auto">
            <LanguageSwitcher />
          </div>
        </header>
        <main className="flex min-h-[calc(100vh-73px)] items-center justify-center px-6 py-12">
          <Card className="w-full max-w-md p-6 sm:p-8">
            <div className="mb-6">
              <h1 className="text-3xl font-bold">{t("Create the Owner account")}</h1>
              <p className="mt-2 text-sm text-muted-foreground">
                {t(
                  "This mill has no accounts yet. The first account is the Owner, who creates every other account.",
                )}
              </p>
            </div>
            <form onSubmit={handleSetup} className="space-y-4">
              <div className="space-y-2">
                <Label htmlFor="setup-name">{t("Full name")}</Label>
                <Input
                  id="setup-name"
                  autoComplete="name"
                  value={fullName}
                  onChange={(event) => setFullName(event.target.value)}
                  maxLength={120}
                  required
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="setup-username">{t("Username")}</Label>
                <Input
                  id="setup-username"
                  type="text"
                  autoCapitalize="none"
                  autoCorrect="off"
                  autoComplete="username"
                  placeholder={t("e.g. abhishek123")}
                  value={username}
                  onChange={(event) => setUsername(event.target.value)}
                  pattern="[a-zA-Z0-9_.@\-]+"
                  required
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="setup-password">{t("Password")}</Label>
                <Input
                  id="setup-password"
                  type="password"
                  autoComplete="new-password"
                  value={password}
                  onChange={(event) => setPassword(event.target.value)}
                  minLength={6}
                  maxLength={72}
                  required
                />
                <p className="text-xs text-muted-foreground">{t("At least 6 characters.")}</p>
              </div>
              <Button type="submit" disabled={loading} className="w-full">
                {loading ? t("Creating...") : t("Create Owner account")}
              </Button>
            </form>
          </Card>
        </main>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-background">
      <header className="flex items-center gap-3 border-b border-border px-6 py-4">
        <div className="grid h-9 w-9 place-items-center rounded-lg bg-primary text-primary-foreground">
          <Wheat className="h-4 w-4" />
        </div>
        <div>
          <div className="font-semibold">{t("Rice Mill Operations")}</div>
          <div className="text-[10px] font-mono uppercase tracking-wider text-muted-foreground">
            {t("SIGN IN")}
          </div>
        </div>
        <div className="ml-auto">
          <LanguageSwitcher />
        </div>
      </header>

      <main className="flex min-h-[calc(100vh-73px)] items-center justify-center px-6 py-12">
        <Card className="w-full max-w-md p-6 sm:p-8">
          <div className="mb-6">
            <h1 className="text-3xl font-bold">{t("Sign in")}</h1>
            <p className="mt-2 text-sm text-muted-foreground">
              {t("Your account determines which tabs and tools are available.")}
            </p>
          </div>
          <form onSubmit={handleSignIn} className="space-y-4">
            <div className="space-y-2">
              <Label htmlFor="username">{t("Username")}</Label>
              <Input
                id="username"
                type="text"
                autoCapitalize="none"
                autoCorrect="off"
                autoComplete="username"
                placeholder={t("e.g. abhishek123")}
                value={username}
                onChange={(event) => setUsername(event.target.value)}
                required
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="password">{t("Password")}</Label>
              <Input
                id="password"
                type="password"
                autoComplete="current-password"
                value={password}
                onChange={(event) => setPassword(event.target.value)}
                required
              />
            </div>
            <Button type="submit" disabled={loading} className="w-full">
              {loading ? t("Signing in...") : t("Sign in")}
            </Button>
          </form>
          <p className="mt-5 text-xs text-muted-foreground">
            {t("Accounts are created by the Owner. Ask them if you need an account.")}
          </p>
        </Card>
      </main>
    </div>
  );
}
