# OpenID Connect provider that signs people in by their Tailscale identity, so
# services here can skip their own passwords. It joins the tailnet as a node of
# its own, https://idp.<tailnet>, so it needs no port on this host; that node
# is logged in by hand once, with the URL it prints to its journal.
#
# Every device on the tailnet belongs to the same Tailscale user, so being
# signed in proves nothing about who is asking. Which devices may use a service
# is decided by grants of tailscale.com/cap/tsidp in the tailnet policy, whose
# extraClaims the service reads the username from.
{ ... }:
{

  services.tsidp = {
    enable = true;
    # Token exchange, for delegating between services; nothing uses it.
    settings.enableSts = false;
  };

}
