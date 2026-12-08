package co.asssie.qrlibre.speaker
import org.junit.Test
import org.junit.Assert.*
class RepeatPlanEnvaxTest {
 @Test fun priorityIntervalsAndSilence() {
    val p = RepeatPlan()
    p.add(1,"aviso 1",true,3,5000,0)
    val a = checkNotNull(p.take(0)); assertTrue(a.first && a.cue)
    p.finished(a,1000,true); assertEquals(5000L,p.waitMs(1000)); assertNull(p.take(5999))
    p.add(2,"aviso 2",true,2,5000,6000)
    val b=checkNotNull(p.take(6000)); assertEquals(2L,b.id)
    p.finished(b,7000,true)
    val a2=checkNotNull(p.take(7000)); assertEquals(1L,a2.id); assertFalse(a2.cue)
    p.finished(a2,8000,true); assertNull(p.take(11999))
    val b2=checkNotNull(p.take(12000)); assertEquals(2L,b2.id); p.finished(b2,12500,true)
    val a3=checkNotNull(p.take(13000)); assertEquals(1L,a3.id); p.finished(a3,14000,true); assertNull(p.waitMs(14000))
    p.add(3,"aviso 3",false,3,5000,15000); val c=checkNotNull(p.take(15000))
    p.add(4,"aviso 4",false,3,5000,15001); p.silenceRepeats(); p.finished(c,16000,true)
    val d=checkNotNull(p.take(16000)); assertEquals(1,d.remaining); p.finished(d,17000,true); assertNull(p.waitMs(17000))
 }
 @Test fun failureAndResetDoNotRepeat() {
    val p=RepeatPlan(); p.add(5,"aviso",false,3,5000,0); val a=checkNotNull(p.take(0))
    p.finished(a,100,false); assertNull(p.waitMs(100))
    p.add(6,"aviso",false,3,5000,200); val b=checkNotNull(p.take(200))
    p.clear(); p.finished(b,300,true); assertNull(p.waitMs(300))
 }
}
