// Demo check-in / no-show history for the admin stats page (this week and last week).
// Every row's title starts with DEMO_PREFIX, so it is easy to spot and to remove:
//   aws lambda invoke --function-name roomres-migrate-dev --payload '{"demoNoShows": true}' out.json
//   aws lambda invoke --function-name roomres-migrate-dev --payload '{"demoNoShowsRemove": true}' out.json
// Only slots that already ended are written, so no demo row ever holds a future slot.
import { and, eq, inArray, like, lt, gt, sql } from 'drizzle-orm';
import type { Db } from './client';
import { bookingEvents, bookings, rooms, users } from './schema';

export const DEMO_PREFIX = '[DEMO]';

const HOUR_MS = 3_600_000;
const DAY_MS = 24 * HOUR_MS;
const BKK_OFFSET_MS = 7 * HOUR_MS;
const CHECK_IN_GRACE_MS = 15 * 60 * 1000;

/** day = days after Monday (0 = Mon), at = Bangkok "HH:MM", hours long, who = index into DEMO_USERS */
interface Slot {
  day: number;
  at: string;
  hours: number;
  room: number;
  who: number;
  came: boolean;
  title: string;
}

// The load-test accounts that exist in Cognito; missing ones are skipped
const DEMO_USERS = ['6709900001', '6709900002', '6709900003', '6709900004', 'paul.smith', 'claude.sandisk'];

// Last week has more no-shows than this week, so the stats page shows a week-over-week change
const LAST_WEEK: Slot[] = [
  { day: 0, at: '13:00', hours: 2, room: 0, who: 0, came: true, title: 'ติวสอบกลางภาค' },
  { day: 0, at: '15:30', hours: 1, room: 1, who: 1, came: false, title: 'ประชุมกลุ่มโปรเจกต์' },
  { day: 1, at: '10:00', hours: 2, room: 2, who: 4, came: true, title: 'สอนเสริม' },
  { day: 1, at: '13:00', hours: 1, room: 0, who: 2, came: false, title: 'อ่านหนังสือกลุ่ม' },
  { day: 2, at: '14:00', hours: 2, room: 1, who: 3, came: true, title: 'ซ้อมนำเสนอ' },
  { day: 2, at: '16:30', hours: 1, room: 3, who: 0, came: false, title: 'ประชุมชมรม' },
  { day: 3, at: '09:00', hours: 2, room: 2, who: 5, came: true, title: 'ประชุมภาควิชา' },
  { day: 3, at: '13:30', hours: 1, room: 1, who: 1, came: false, title: 'ทำการบ้าน' },
  { day: 4, at: '10:00', hours: 2, room: 0, who: 3, came: true, title: 'ติวสอบ' },
  { day: 4, at: '14:00', hours: 1, room: 3, who: 2, came: true, title: 'สัมภาษณ์งาน' },
];

const THIS_WEEK: Slot[] = [
  { day: 0, at: '13:00', hours: 2, room: 1, who: 0, came: true, title: 'ติวสอบปลายภาค' },
  { day: 0, at: '15:30', hours: 1, room: 0, who: 2, came: true, title: 'ประชุมกลุ่มโปรเจกต์' },
  { day: 1, at: '10:00', hours: 2, room: 2, who: 4, came: true, title: 'สอนเสริม' },
  { day: 1, at: '14:00', hours: 1, room: 3, who: 1, came: false, title: 'อ่านหนังสือกลุ่ม' },
  { day: 2, at: '09:00', hours: 1, room: 0, who: 3, came: true, title: 'ซ้อมนำเสนอ' },
  { day: 2, at: '10:30', hours: 1, room: 1, who: 0, came: false, title: 'ประชุมชมรม' },
  { day: 3, at: '13:00', hours: 2, room: 2, who: 5, came: true, title: 'ประชุมภาควิชา' },
  { day: 4, at: '10:00', hours: 1, room: 3, who: 2, came: true, title: 'ติวสอบ' },
];

/** Monday 00:00 Bangkok of the week that contains `now` */
function mondayBkk(now: number): number {
  const bkk = new Date(now + BKK_OFFSET_MS);
  const midnight = Date.UTC(bkk.getUTCFullYear(), bkk.getUTCMonth(), bkk.getUTCDate()) - BKK_OFFSET_MS;
  return midnight - ((bkk.getUTCDay() + 6) % 7) * DAY_MS;
}

const slotStart = (monday: number, s: Slot) => {
  const [h, m] = s.at.split(':').map(Number);
  return new Date(monday + s.day * DAY_MS + h * HOUR_MS + m * 60_000);
};

export interface DemoNoShowResult {
  inserted: number;
  noShows: number;
  checkedIn: number;
  /** Already-ended slots skipped because a real booking holds that room and time */
  skippedOverlap: number;
  /** True when demo rows already existed, so nothing was inserted */
  alreadyPresent: boolean;
}

export async function runDemoNoShows(db: Db, now = Date.now()): Promise<DemoNoShowResult> {
  const result: DemoNoShowResult = { inserted: 0, noShows: 0, checkedIn: 0, skippedOverlap: 0, alreadyPresent: false };

  const [existing] = await db
    .select({ n: sql<number>`count(*)::int` })
    .from(bookings)
    .where(like(bookings.title, `${DEMO_PREFIX}%`));
  if (existing.n > 0) return { ...result, alreadyPresent: true };

  const people = await db
    .select({ id: users.id, username: users.username, role: users.role })
    .from(users)
    .where(inArray(users.username, [...DEMO_USERS, 'staff']));
  const byName = new Map(people.map((p) => [p.username, p]));
  const staff = byName.get('staff');
  // A stable choice of rooms anyone may book
  const roomRows = await db
    .select({ id: rooms.id })
    .from(rooms)
    .where(and(eq(rooms.status, 'AVAILABLE'), sql`${rooms.deletedAt} IS NULL`, sql`'STUDENT' = ANY(${rooms.allowedRoles})`))
    .orderBy(rooms.roomName)
    .limit(4);
  if (roomRows.length === 0) return result;

  const thisMonday = mondayBkk(now);
  const weeks: [number, Slot[]][] = [
    [thisMonday - 7 * DAY_MS, LAST_WEEK],
    [thisMonday, THIS_WEEK],
  ];

  await db.transaction(async (tx) => {
    for (const [monday, slots] of weeks) {
      for (const s of slots) {
        const user = byName.get(DEMO_USERS[s.who]);
        const room = roomRows[s.room % roomRows.length];
        const start = slotStart(monday, s);
        const end = new Date(start.getTime() + s.hours * HOUR_MS);
        if (!user || (user.role !== 'STUDENT' && user.role !== 'LECTURER')) continue;
        // Only finished slots; a no-show also needs its grace period to have passed
        if (end.getTime() > now || (!s.came && start.getTime() + CHECK_IN_GRACE_MS > now)) continue;

        // A checked-in booking stays APPROVED, which the no-overlap constraint covers: skip taken slots
        if (s.came) {
          const [clash] = await tx
            .select({ id: bookings.id })
            .from(bookings)
            .where(
              and(
                eq(bookings.roomId, room.id),
                inArray(bookings.status, ['PENDING', 'APPROVED']),
                lt(bookings.startTime, end),
                gt(bookings.endTime, start),
              ),
            )
            .limit(1);
          if (clash) {
            result.skippedOverlap++;
            continue;
          }
        }

        const requestedAt = new Date(start.getTime() - 2 * DAY_MS);
        const approvedAt = new Date(start.getTime() - DAY_MS);
        const checkedInAt = new Date(start.getTime() + 5 * 60_000);
        const markedAt = new Date(start.getTime() + CHECK_IN_GRACE_MS + 60_000);
        const [row] = await tx
          .insert(bookings)
          .values({
            userId: user.id,
            roomId: room.id,
            bookingType: user.role === 'LECTURER' ? 'CLASS' : 'STUDENT_BOOKING',
            title: `${DEMO_PREFIX} ${s.title}`,
            startTime: start,
            endTime: end,
            status: s.came ? 'APPROVED' : 'NO_SHOW',
            attendeeCount: 5,
            reviewedBy: staff?.id ?? null,
            reviewedAt: approvedAt,
            checkedInAt: s.came ? checkedInAt : null,
            requiresCheckIn: true,
            createdAt: requestedAt,
            updatedAt: s.came ? checkedInAt : markedAt,
          })
          .returning({ id: bookings.id });

        await tx.insert(bookingEvents).values([
          { bookingId: row.id, actorId: user.id, action: 'CREATED' as const, createdAt: requestedAt },
          { bookingId: row.id, actorId: staff?.id ?? null, action: 'APPROVED' as const, createdAt: approvedAt },
          s.came
            ? { bookingId: row.id, actorId: user.id, action: 'CHECKED_IN' as const, createdAt: checkedInAt }
            : { bookingId: row.id, actorId: null, action: 'NO_SHOW' as const, createdAt: markedAt },
        ]);
        result.inserted++;
        if (s.came) result.checkedIn++;
        else result.noShows++;
      }
    }
  });
  return result;
}

/** Deletes only demo rows (their events go with them: ON DELETE CASCADE) */
export async function removeDemoNoShows(db: Db): Promise<{ removed: number }> {
  const removed = await db
    .delete(bookings)
    .where(like(bookings.title, `${DEMO_PREFIX}%`))
    .returning({ id: bookings.id });
  return { removed: removed.length };
}
