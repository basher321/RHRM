"""Service functions: the SQL behind the routers, and the approval handlers (spec 32 F).

Importing a service module registers its handlers in app.approvals.HANDLERS; the routers
import their services, and app.main imports every router, so all handlers are known
before the first request. Services do not check permissions: routers do (require()),
and for an approved request the checker's approval stands in for the maker's.
"""
