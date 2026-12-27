// This extra test translation unit wraps the local PADIVP scene to reach
// Havana's native break event. Do not link World.obj into this driver.
#include "World.cpp"
#include <hk_physics/constraint/breakable_constraint/breakable_constraint_bp.h>
#include <hk_physics/constraint/breakable_constraint/breakable_constraint.h>
#include <cstdio>
#include <cstdlib>

static void checkResult(int r) { if(!r) std::abort(); }
static PADIVPSurface *rod(float x,float y,float z) {
    PADIVPVector corners[8];
    for (int i=0;i<8;i++) corners[i]={(i&1)?x:-x,(i&2)?y:-y,(i&4)?z:-z};
    int count=8;
    return PADIVPBuild(corners,count,&count,1);
}

struct BreakEvents : IVP_Listener_Constraint {
    Joint *joint=nullptr;
    int count=0;
    void event_constraint_broken(IVP_Constraint *) override { std::abort(); }
    void event_constraint_broken(hk_Breakable_Constraint *) override {
        checkResult(joint && joint->active);
        joint->system->deactivate();
        joint->active=false;
        ++count;
    }
};

static void ropeLimit(PADIVPScene *s,BreakEvents &events,float low,float high,float limit, float offset) {
    hk_Stiff_Spring_BP spring;
    spring.m_tau=1;
    spring.m_min_length=low*inch;
    spring.m_length=high*inch;
    spring.m_translation_os_ks[0].set(0,0,offset*inch);
    spring.m_translation_os_ks[1].set(0,0,offset*inch);
    std::unique_ptr<Joint> joint(new Joint(s->env));
    hk_Breakable_Constraint_BP wrap;
    wrap.m_real_constraint=new hk_Stiff_Spring_Constraint(static_cast<hk_Environment*>(s->env), &spring,
        static_cast<hk_Rigid_Body*>(s->lookup(1)->object),static_cast<hk_Rigid_Body*>(s->lookup(2)->object));
    wrap.m_linear_strength=limit*inch;
    wrap.m_angular_strength=1e12f;
    wrap.m_bodyMassScale[0]=wrap.m_bodyMassScale[1]=1;
    joint->items.push_back(new hk_Breakable_Constraint(joint->system,&wrap));
    events.joint=joint.get();
    s->joints.push_back(std::move(joint));
}

static void weldLimit(PADIVPScene *s,BreakEvents &events,float force,float torque) {
    hk_Fixed_BP bp;
    IVP_U_Matrix relative;
    relative.init();
    relative.vv=position({24,0,0});
    relative.get_4x4_column_major(reinterpret_cast<float*>(&bp.m_transform_os_ks));
    bp.m_tau=1;
    std::unique_ptr<Joint> joint(new Joint(s->env));
    hk_Breakable_Constraint_BP wrap;
    wrap.m_real_constraint=new hk_Fixed_Constraint(static_cast<hk_Environment*>(s->env),&bp,
        static_cast<hk_Rigid_Body*>(s->lookup(1)->object),static_cast<hk_Rigid_Body*>(s->lookup(2)->object));
    wrap.m_linear_strength=force>0 ? force*inch : 1e12f;
    wrap.m_angular_strength=torque>0 ? torque*(3.14159265358979323846f/180) : 1e12f;
    wrap.m_bodyMassScale[0]=wrap.m_bodyMassScale[1]=1;
    joint->items.push_back(new hk_Breakable_Constraint(joint->system,&wrap));
    events.joint=joint.get();
    s->joints.push_back(std::move(joint));
}

int main() {
    puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts,broken");
    for(int test=0;test<16;++test) {
        auto s=PADIVPCreate({0,0,-800},.015f);
        BreakEvents events;
        s->env->add_listener_constraint_global(&events);
        bool bars=test>=6 && test<=9;
        bool chain=test>=14;
        auto first=bars?rod(20,2,2):rod(8,8,8);
        auto second=bars?rod(2,20,2):rod(8,8,8);
        PADIVPBody a{};
        a.mass=12; a.inertia={.33f,.33f,.33f}; a.pose.rotation.w=1;
        a.collision=1; a.pose.origin.z=48;
        auto b=a;
        b.pose.origin.x=24;
        if(test<2 || test==10 || test==11 || chain) b.pose.velocity.x=60;
        if(test==12 || test==13) b.pose.spin.x=180;
        if(test==2) b.pose.velocity.x=75;
        if(test==3) { a.immovable=1; b.gravity=1; }
        if(test==4) { a.mass=4; b.mass=18; b.pose.velocity={70,18,-6}; }
        if(test==5) { b.pose.velocity.x=120; }
        if(test==6 || test==9) {
            a.pose.rotation={.173648178f,0,0,.984807753f};
            b.pose.rotation={0,-.258819045f,0,.965925826f};
            b.pose.origin={5,3,55};
            b.pose.velocity.z=-130;
            if(test==9) { a.pose.spin.z=75; b.pose.spin.x=120; }
        }
        if(test==7 || test==8) {
            b.pose.origin={test==7?5.f:19.f,3,53};
            a.pose.spin.x=1000; b.pose.spin.y=-1000;
        }
        checkResult(PADIVPAdd(s,1,first,&a));
        checkResult(PADIVPAdd(s,2,second,&b));
        if(chain) {
            auto third=a;
            third.pose.origin.x=48;
            third.pose.velocity={-30,18,-12};
            checkResult(PADIVPAdd(s,3,first,&third));
        }
        if(test>=10) {
            if(test==14) {
                ropeLimit(s,events,24,24,50,0);
                checkResult(PADIVPAttachFixed(s,2,3,{24,0,0},{0,0,0,1}));
            } else {
                const float force=test==10 || test==15 ? 103 : test==11 ? 105 : 0;
                const float torque=test==12 ? 29.6f : test==13 ? 29.8f : 0;
                weldLimit(s,events,force,torque);
                if(test==15) checkResult(PADIVPAttachRope(s,2,3,{},{},24,24));
            }
        } else if(!bars) {
            const float loads[]={51.9f,52.1f,40,25,20,70};
            ropeLimit(s,events,test==2?12:24,test==2?30:24,loads[test],test==4?5:0);
        }
        for(int step=1;step<=60;++step) {
            PADIVPPose body[3]{};
            checkResult(PADIVPAdvance(s,body,chain ? 3 : 2));
            for(int i=0;i<(chain ? 3 : 2);++i) {
                const auto &x=body[i];auto q=x.rotation;
                printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d,%d\n",
                    2*test+i+(test==15),step,x.origin.x,x.origin.y,x.origin.z,x.velocity.x,x.velocity.y,x.velocity.z,x.spin.x,x.spin.y,x.spin.z,
                    q.x,q.y,q.z,q.w,x.sleeping,PADIVPContacts(s,nullptr,0),events.count);
            }
        }
        s->env->remove_listener_constraint_global(&events);
        PADIVPDestroy(s);
        PADIVPFreeSurface(first);
        PADIVPFreeSurface(second);
    }
}
