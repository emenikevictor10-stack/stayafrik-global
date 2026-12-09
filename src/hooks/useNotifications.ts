import { useEffect, useState, useCallback } from "react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/contexts/AuthContext";
import { useLocation } from "react-router-dom";
import { notificationVisible, type NotificationScope } from "@/lib/notification-scope";

export type Notification = {
  id: string;
  user_id: string;
  type: string;
  title: string;
  body: string | null;
  link: string | null;
  read_at: string | null;
  created_at: string;
};

export const useNotifications = () => {
  const { user } = useAuth();
  const { pathname } = useLocation();
  const scope: NotificationScope = /^\/admin(?:\/|$)/.test(pathname) ? "staff" : "guest";
  const [items, setItems] = useState<Notification[]>([]);
  const [loading, setLoading] = useState(true);

  const refresh = useCallback(async () => {
    if (!user) { setItems([]); setLoading(false); return; }
    let query = supabase
      .from("notifications")
      .select("*")
      .eq("user_id", user.id);
    query = scope === "staff" ? query.eq("type", "staff") : query.neq("type", "staff");
    const { data } = await query
      .order("created_at", { ascending: false })
      .limit(100);
    setItems(((data as Notification[]) || []).filter(n => notificationVisible(n, scope)));
    setLoading(false);
  }, [user, scope]);

  useEffect(() => {
    setItems([]);
    setLoading(true);
    refresh();
    if (!user) return;
    const ch = supabase
      .channel(`notifs:${user.id}:${Math.random().toString(36).slice(2)}`)
      .on(
        "postgres_changes",
        { event: "*", schema: "public", table: "notifications", filter: `user_id=eq.${user.id}` },
        () => refresh(),
      )
      .subscribe();
    return () => { supabase.removeChannel(ch); };
  }, [user, refresh]);

  const unread = items.filter((n) => !n.read_at).length;

  const markAllRead = async () => {
    if (!user) return;
    const ids = items.filter(n => !n.read_at).map(n => n.id);
    if (!ids.length) return;
    await supabase.from("notifications").update({ read_at: new Date().toISOString() }).eq("user_id", user.id).in("id", ids).is("read_at", null);
    refresh();
  };

  const markRead = async (id: string) => {
    await supabase.from("notifications").update({ read_at: new Date().toISOString() }).eq("id", id);
    refresh();
  };

  return { items, loading, unread, refresh, markAllRead, markRead };
};
