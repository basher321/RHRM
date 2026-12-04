# 34 - Joining and release APIs (M02): appointments, transfer orders, promotion orders, charge handovers

Purpose
Expose database step 07 (migration 008) so HR can record an appointment, issue it, and
create the employee on joining; issue, release and join transfer and promotion orders;
and record charge handovers. This is the step that gives a new employee their first
posting, designation, class and 'employed' status (spec 33 left these to "step 34").

Written by Claude on 2026-11-23 at the user's request (no spec was provided); the
database already enforces every rule below, the API only exposes it.

Scope
Exactly these files:
1. backend/app/schemas/orders.py, backend/app/services/orders.py,
   backend/app/routers/orders.py.
2. Change to backend/app/main.py (include the router).
3. backend/tests/test_b49_appointments.py, test_b50_transfer_orders.py,
   test_b51_promotion_orders.py, test_b52_charge_handovers.py.
No migration. No letter / PDF output (step 41). No transfer requests or promotion
cycles (step 35).

Contract

A. Common rules
  - Resources and permissions are those of the database: appointments and charge
    handovers use 'service_events', transfer orders 'transfers', promotion orders
    'promotions'. Listing needs 'view'; create and edit need 'create' / 'edit'; issue
    needs 'approve' (the database also refuses the maker issuing their own order).
  - Every list uses the list pattern (spec 32 A); every record carries "version"; every
    change sends it back (spec 32 B); a stale version gives 409 'stale_version'.
  - Status changes are separate POST endpoints. Allowed transitions come from
    hr.check_order_status (migration 008); any other gives 422 from the database
    message (check_violation mapped as today).
  - Records are never deleted: "cancel" sets status 'cancelled' with a cancel_reason.
  - Only a draft can be edited (PATCH on another status -> 409 'not_draft').
  - Each list row includes the employee's employee_no and current name_en (and office,
    designation and post names) so the screen needs no second call.

B. Appointments - /api/v1/appointments
  GET    /appointments                     list; fields status, office, designation,
                                           order_date, join_by_date, order_no; keyword
                                           over order_no, candidate_name_en/bn.
  GET    /appointments/{id}
  POST   /appointments                     draft: order_no?, order_date, candidate_name_en,
                                           candidate_name_bn?, father_name_en, address_text,
                                           office_id, department_id?, designation_id,
                                           post_id, class_id, join_by_date, comments?
  PATCH  /appointments/{id}                draft only; same fields.
  POST   /appointments/{id}/issue          {version}
  POST   /appointments/{id}/cancel         {version, reason}
  POST   /appointments/{id}/lapse          {version}   (issued, not joined in time)
  POST   /appointments/{id}/join           {version, joined_on, employee: EmployeeCreate}
       Creates the employee (spec 33 create, field rules apply; appointed_office_id and
       joining_date are forced to the appointment's office and joined_on), then sets
       employee_id, joined_on and status 'joined' in the same transaction, which makes
       the database write the first posting, 'employed' status and class rows. Needs
       employee_records 'create' as well as service_events 'edit'.
       Answer: {appointment, employee}.

C. Transfer orders - /api/v1/transfer-orders
  GET    /transfer-orders                  list; fields status, employee, to_office,
                                           from_office, order_date, release_date, joined_on.
  GET    /transfer-orders/{id}
  POST   /transfer-orders                  draft: order_no?, order_date, employee_id,
                                           to_office_id, to_department_id?, to_post_id,
                                           to_designation_id?, reason?, comments?
  PATCH  /transfer-orders/{id}             draft only.
  POST   /transfer-orders/{id}/issue       {version}
  POST   /transfer-orders/{id}/release     {version, release_date}
  POST   /transfer-orders/{id}/join        {version, joined_on}
  POST   /transfer-orders/{id}/stay        {version, reason}   (issued only)
  POST   /transfer-orders/{id}/cancel      {version, reason}

D. Promotion orders - /api/v1/promotion-orders
  GET    /promotion-orders                 list; fields status, employee, to_office,
                                           to_designation, order_date, joined_on.
  GET    /promotion-orders/{id}
  POST   /promotion-orders                 draft: order_no?, order_date, employee_id,
                                           to_designation_id, to_post_id, to_office_id,
                                           to_department_id?, promotion_effective_date,
                                           comments?
  PATCH  /promotion-orders/{id}            draft only.
  POST   /promotion-orders/{id}/issue      {version}
  POST   /promotion-orders/{id}/release    {version, release_date}   (Promotion Release)
  POST   /promotion-orders/{id}/join       {version, joined_on}      (Promotion Joining)
  POST   /promotion-orders/{id}/cancel     {version, reason}

E. Charge handovers - /api/v1/charge-handovers
  GET    /charge-handovers                 list; fields status, office, handover_date,
                                           handed_over_by, taken_over_by.
  GET    /charge-handovers/{id}
  POST   /charge-handovers                 draft: office_id, post_id, handed_over_by,
                                           taken_over_by, handover_date,
                                           transfer_order_id?, promotion_order_id?, remarks?
  PATCH  /charge-handovers/{id}            draft only.
  POST   /charge-handovers/{id}/complete   {version}
  POST   /charge-handovers/{id}/cancel     {version, reason}

F. Tests (backend, against rakub_hr_dev, each in a rolled-back transaction)
  b49 appointment: create draft, edit, maker cannot issue (403/422), checker issues,
      join creates the employee with posting, status 'employed' and class; joining a
      draft fails; cancel sets cancel_reason; PATCH after issue -> 409 'not_draft'.
  b50 transfer: draft -> issue -> release -> join moves the posting (old effective_to =
      joined_on); a second open order for the same employee fails; stay works on issued.
  b51 promotion: lower or equal designation fails; same-office issued -> joined works;
      another office needs a release first.
  b52 charge handover: same person twice fails; complete sets completed_at; list shows
      both names.
