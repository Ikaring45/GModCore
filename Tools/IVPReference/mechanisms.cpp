// Windows oracle for integral constraints. The local scene provides the
// same rigid bodies, timer, gravity and SI conversions as the other drivers.
#include "World.cpp"
// Its virtual setup method is declared inline. Keep the definition
// visible here and leave this one object out of the link in run.py.
#include "Generated/pulley_constraint.cpp"
#include <hk_physics/constraint/prismatic/prismatic_bp.h>
#include <hk_physics/constraint/prismatic/prismatic_constraint.h>
#include <hk_physics/constraint/hinge/hinge_bp.h>
#include <hk_physics/constraint/hinge/hinge_constraint.h>
#include <cstdio>
#include <cstdlib>

static void requireOk(int ok) { if (!ok) std::abort(); }
static constexpr float rad = 3.14159265358979323846f / 180.f;
static void point(hk_Vector3 &out,Vec v) { out.set(v.x*inch,-v.z*inch,v.y*inch); }

static void connect(PADIVPScene *s,int test,int first) {
    auto *a=static_cast<hk_Rigid_Body*>(s->lookup(first)->object);
    auto *b=static_cast<hk_Rigid_Body*>(s->lookup(first+1)->object);
    std::unique_ptr<Joint> joint(new Joint(s->env));
    if (test<6) {
        hk_Pulley_BP bp;
        float gear=test==3 ? 2 : 1;
        bp.m_gearing=gear;
        bp.m_is_rigid=test!=1 && test!=2;
        bp.m_length=(32*(1+gear)+(test==2?6:0))*inch;
        float x=(first-1)*32.f;
        float offset=test==4?4.f:0.f;
        point(bp.m_translation_os_ks[0],{0,offset,0});
        point(bp.m_translation_os_ks[1],{0,-offset,0});
        point(bp.m_worldspace_point[0],{x,offset,80});
        point(bp.m_worldspace_point[1],{x+32,-offset,80});
        joint->items.push_back(new hk_Pulley_Constraint(joint->system,&bp,a,b));
    } else if (test<12) {
        hk_Prismatic_BP bp;
        point(bp.m_transform_Ros_Aos.m_translation,{32,0,0});
        if (test==10) {
            bp.m_axis_Ros.set(1,-1,2);
            bp.m_axis_Ros.normalize();
        } else bp.m_axis_Ros.set(1,0,0);
        hk_Constraint_Limit_BP limit;
        if (test==7 || test==11) limit.set_limits(-3*inch,5*inch);
        if (test==8) limit.set_friction(50*inch);
        if (test==9 || test==11) limit.set_motor(18*inch,800*inch);
        bp.m_limit.init_limit(limit,1);
        joint->items.push_back(new hk_Prismatic_Constraint(joint->system,&bp,a,b));
    } else if (test==18) {
        // CPhysicsConstraint::ConvertRagdollToHinge, only Z is unlocked.
        hk_Hinge_BP bp;
        for(int i=0;i<2;++i) {
            point(bp.m_axis_os[i].m_origin,{i?-16.f:16.f,2,1});
            bp.m_axis_os[i].m_direction.set(0,-1,0);
            bp.m_axis_perp_os[i].set(1,0,0);
        }
        bp.m_limit.set_limits(-13*rad,7*rad);
        joint->items.push_back(new hk_Hinge_Constraint(joint->system,&bp,a,b));
    } else {
        hk_Limited_Ball_Socket_BP src;
        src.m_constrainTranslation=test!=14;
        for(int i=0;i<2;++i) point(src.m_transform_os_ks[i].get_translation(),{i?-16.f:16.f,2,1});
        float lo[]={-18,-12,-7}, hi[]={18,12,13};
        if (test==12) for(int i=0;i<3;i++) { lo[i]=-90; hi[i]=90; }
        if (test==15) { lo[0]=-5;hi[1]=23;lo[2]=-17; }
        if (test==16) lo[0]=hi[0]=0;
        const int axes[]={0,2,1};
        for(int i=0;i<3;i++) {
            src.m_angular_limits[axes[i]].set((i==2?-hi[i]:lo[i])*rad,(i==2?-lo[i]:hi[i])*rad);
        }
        hk_Ragdoll_Constraint_BP_Builder builder;
        builder.initialize_from_limited_ball_socket_bp(&src,a,b);
        auto *bp=(hk_Ragdoll_Constraint_BP*)builder.get_blueprint();
        bp->m_tau=1;
        float friction[]={.09f,.17f,.24f};
        for (int i=0;i<3;i++) {
            int sourceAxis=axes[bp->m_axisMap[i]];
            bp->m_limits[i].set_motor(0,test==17 ? friction[sourceAxis]*12 : 0);
        }
        joint->items.push_back(new hk_Ragdoll_Constraint(joint->system,bp,a,b));
    }
    s->joints.push_back(std::move(joint));
}

int main() {
    std::puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts");
    PADIVPVector corners[8];
    for (int k=0;k<8;++k) corners[k]={(k&1)?8.f:-8.f,(k&2)?8.f:-8.f,(k&4)?8.f:-8.f};
    int count=8;
    auto *box=PADIVPBuild(corners,count,&count,1);
    requireOk(box!=nullptr);
    for (int pass=0;pass<22;++pass) {
        auto *s=PADIVPCreate({0,0,-800},.015f);
        int n=pass<19 ? 2 : pass==21 ? 4 : 3;
        for (int k=0;k<n;++k) {
            PADIVPBody body{};
            body.mass=12;
            body.inertia={.33f,.33f,.33f};
            body.pose.rotation.w=1;
            body.pose.origin={32.f*k,0,48};
            if (pass==5) { body.mass=k?18:6;body.gravity=1; }
            if (pass==7 || pass==9 || pass==11) body.immovable=k==0;
            if (k==n-1) {
                if (pass<5) body.pose.velocity={0,0,pass==1?60.f:-60.f};
                if (pass>=6) {
                    body.pose.velocity={50,23,-17};
                    body.pose.spin=pass<12 ? Vec{10,-20,35}:Vec{118,-92,155};
                }
            }
            requireOk(PADIVPAdd(s,k+1,box,&body));
        }
        if(pass<19) connect(s,pass,1);
        if(pass==19) {connect(s,0,1);connect(s,6,2);}
        if(pass==20) {connect(s,13,1);connect(s,0,2);}
        if(pass==21) {connect(s,13,3);connect(s,4,2);connect(s,6,1);}
        for(int tick=1;tick<=60;++tick) {
            PADIVPPose state[4]{};
            requireOk(PADIVPAdvance(s,state,n));
            int contacts=PADIVPContacts(s,nullptr,0);
            for(int k=0;k<n;++k) {
                const auto &x=state[k];auto p=x.origin,v=x.velocity,w=x.spin;auto q=x.rotation;
                std::printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d\n",
                    pass*10+k,tick,p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w,x.sleeping,contacts);
            }
        }
        PADIVPDestroy(s);
    }
    PADIVPFreeSurface(box);
}
