// GAP-04 (spec 904): training batches with their nominations (nominate, confirm, release,
// attended, completed with certificate number) and training feedback (trainee / instructor).

import { Children } from "@/components/Children";
import type { RegisterDef } from "@/components/Register";
import { act, capText, coded, date, EMP_COLS, EMP_CONDS, opts, REG, ro, st, text, x100 } from "./common";

const BATCH_STATUS = opts(["planned", "nominations_open", "ordered", "running", "completed", "cancelled"]);
const NOTE = { k: "remarks", t: "Comments", type: "area" as const };

export const TRAINING_BATCHES: RegisterDef = {
  key: "train.batch",
  title: "Training Batches and Nominations",
  sub: "Plan a batch, open nominations, nominate employees, issue the training order, release them, then record attendance and completion (certificate number is generated).",
  url: REG("train.batch"),
  resource: "training",
  search: "Search batch, course, institute or order no.",
  cols: [text("batch_code", "Batch", "code"), text("course_title_en", "Course Title"), text("institute_name_en", "Name of Institute"), date("start_date", "From", "start_date"), date("end_date", "To"), text("capacity", "Capacity"), text("confirmed_count", "Confirmed"), text("order_no", "Order No.")],
  conds: [{ t: "Status", f: "status", type: "text", opts: BATCH_STATUS }, { t: "Course", f: "course", type: "uuid", lookup: "training_courses" }, { t: "From", f: "start_date", type: "date" }],
  fields: [
    { k: "batch_code", t: "Batch code", req: true, edit: false },
    { k: "course_id", t: "Course Title", type: "lookup", lookup: "training_courses", disp: "course_title_en", req: true, edit: false },
    { k: "institute_id", t: "Name of Institute", type: "lookup", lookup: "training_institutes", disp: "institute_name_en", req: true },
    { k: "venue", t: "Venue / address" },
    { k: "delivery", t: "Type", type: "select", opts: [["in_house", "In-house"], ["external", "External"]], req: true },
    { k: "start_date", t: "Start date", type: "date", req: true },
    { k: "end_date", t: "End date", type: "date", req: true },
    { k: "capacity", t: "Trainees per batch", type: "number", req: true },
    { k: "coordinator_employee_id", t: "Coordinator", type: "employee", disp: "coordinator_name_en" },
    ro("institute_address", "Address of Institute"),
    ro("order_date", "Order date", "date"),
  ],
  editable: st("planned", "nominations_open"),
  links: [
    { label: "Requisitions", key: "train.rq" },
    { label: "Feedback", key: "train.fb" },
  ],
  actions: [
    act("Open nominations", "open", "edit", st("planned")),
    act("Issue training order", "order", "approve", st("planned", "nominations_open"), { ask: [{ k: "order_no", t: "Order No. (empty = next number)" }, { k: "order_date", t: "Order date", type: "date" }], pri: true }),
    act("Running", "run", "edit", st("ordered")),
    act("Completed", "complete", "edit", st("running")),
    act("Cancel", "cancel", "edit", st("planned", "nominations_open", "ordered"), { bad: true }),
  ],
  viewExtra: (r) => (
    <Children
      parent={String(r.id)}
      locked={!["planned", "nominations_open", "ordered"].includes(String(r.status))}
      def={{
        key: "train.batch.noms",
        title: "Nominations",
        resource: "training",
        parentField: "batch_id",
        cols: [...EMP_COLS, text("nominee_designation", "Designation"), text("office_name_en", "Present working place"), date("release_date", "Released"), date("completed_on", "Completed"), text("certificate_no", "Certificate No.")],
        status: (x) => capText(x.status) + (x.repeat_warning ? " (repeat)" : ""),
        fields: [{ k: "employee_id", t: "Employee", type: "employee", req: true, edit: false }, NOTE],
        actions: [
          act("Confirm", "confirm", "approve", st("nominated"), { ask: [{ k: "repeat_override_reason", t: "Reason if trained on this course within the repeat period" }, NOTE], pri: true }),
          act("Reject", "reject", "approve", st("nominated"), { ask: [NOTE], bad: true }),
          act("Release", "release", "edit", st("confirmed"), { ask: [{ k: "release_date", t: "Release date (on or before the start)", type: "date", req: true }] }),
          act("Attended", "attended", "edit", st("released")),
          act("Absent", "absent", "edit", st("released"), { ask: [NOTE], bad: true }),
          act("Completed", "complete", "edit", st("attended"), { ask: [{ k: "completed_on", t: "Completed on", type: "date", req: true }, { k: "certificate_no", t: "Certificate No. (empty = next number)" }, { k: "result_text", t: "Result" }], pri: true }),
          act("Withdraw", "withdraw", "edit", st("nominated", "confirmed", "released"), { ask: [NOTE], bad: true }),
        ],
      }}
    />
  ),
};

export const TRAINING_FEEDBACK: RegisterDef = {
  key: "train.fb",
  title: "Training Feedback",
  sub: "Feedback from trainees (their own) and instructors (batch coordinator or training staff) on attended and completed training, for assessing effectiveness and impact.",
  url: REG("train.fb"),
  resource: "training",
  cols: [...EMP_COLS, text("course_title_en", "Course Title"), text("batch_code", "Batch", "batch"), coded("feedback_kind", "From"), x100("rating_x100", "Rating (1-5)"), text("comments", "Comments")],
  conds: [...EMP_CONDS, { t: "From", f: "kind", type: "text", opts: [["trainee", "Trainee"], ["instructor", "Instructor"]] }],
  fields: [
    { k: "nomination_id", t: "Training (batch - employee)", type: "lookup", lookup: "training_nominations", req: true, edit: false },
    { k: "feedback_kind", t: "From", type: "select", opts: [["trainee", "Trainee"], ["instructor", "Instructor"]], req: true, edit: false },
    { k: "rating_x100", t: "Rating (1 to 5)", type: "x100", req: true, min: 1, max: 5, edit: false },
    { k: "comments", t: "Comments", type: "area", edit: false },
  ],
  status: () => "",
  editable: () => false,
  links: [{ label: "Batches", key: "train.batch" }],
  emp: ["employee"],
};

