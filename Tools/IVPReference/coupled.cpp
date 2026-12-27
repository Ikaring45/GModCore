// Simultaneous impacts and joint chains. Access the local scene's Havana
// controllers without changing the public C API of the reference build.
#include "World.cpp"
#include <hk_physics/constraint/ball_socket/ball_socket_bp.h>
#include <hk_physics/constraint/ball_socket/ball_socket_constraint.h>
#include <hk_physics/constraint/hinge/hinge_bp.h>
#include <hk_physics/constraint/hinge/hinge_constraint.h>
#include <cstdio>
#include <cstdlib>

static void checkResult(int ok) { if (!ok) std::abort(); }
static PADIVPSurface *block(float x,float y,float z) {
    PADIVPVector corners[8];
    for (int i=0;i<8;++i) corners[i]={(i&1)?x:-x,(i&2)?y:-y,(i&4)?z:-z};
    int count=8;
    auto *shape=PADIVPBuild(corners,count,&count,1);
    checkResult(shape!=nullptr);
    return shape;
}

static void pin(PADIVPScene *s,int first,bool hinge,Vec axis,Vec offset,float strength,float friction=0,int drive=0) {
    auto *a=static_cast<hk_Rigid_Body*>(s->lookup(first)->object);
    auto *b=static_cast<hk_Rigid_Body*>(s->lookup(first+1)->object);
    std::unique_ptr<Joint> joint(new Joint(s->env));
    hk_Vector3 p[2];
    for (int k=0;k<2;k++) p[k].set((k==0?12:-12)*inch,-offset.z*inch,offset.y*inch);
    if (hinge) {
        hk_Hinge_BP bp;
        bp.m_tau=strength;
        if (friction>0) bp.m_limit.set_motor(0,friction*1000.f*(3.14159265358979323846f/180));
        const float rad=3.14159265358979323846f/180;
        if (drive==16 || drive==17) bp.m_limit.set_motor(90*rad,1000*rad);
        if (drive==15 || drive==17) bp.m_limit.set_limits(-5*rad,8*rad);
        for (int k=0;k<2;k++) {
            bp.m_axis_os[k].m_origin=p[k];
            bp.m_axis_os[k].m_direction.set(axis.x,-axis.z,axis.y);
            bp.m_axis_os[k].m_direction.normalize();
        }
        joint->items.push_back(new hk_Hinge_Constraint(joint->system,&bp,a,b));
    } else {
        hk_Ball_Socket_BP bp;
        bp.m_strength=strength;
        bp.m_translation_os_ks[0]=p[0];
        bp.m_translation_os_ks[1]=p[1];
        joint->items.push_back(new hk_Ball_Socket_Constraint(joint->system,&bp,a,b));
    }
    s->joints.push_back(std::move(joint));
}

int main() {
    std::puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts");
    for (int pass=0;pass<18;++pass) {
        auto *s=PADIVPCreate({0,0,-800},.015f);
        auto *shape=block(8,8,8);
        auto *plank=block(8,28,8);
        int n=pass==4 ? 5 : pass==12 ? 4 : (pass<7 || pass==10) ? 3 : 2;
        for (int k=0;k<n;++k) {
            PADIVPBody b{};
            b.mass=12;
            b.inertia={.33f,.33f,.33f};
            b.pose.rotation.w=1;
            b.pose.origin.z=48;
            b.collision=1;
            auto *model=shape;
            if (pass>=7) {
                b.pose.origin.x=k*24.f;
                if (pass==9) { b.immovable=k==0; b.gravity=k!=0; }
                if (pass==11 || pass==12) {
                    b.mass=6.f*(k+1);
                    b.inertia={.15f*(k+1),.16f*(k+1),.19f*(k+1)};
                }
                if (k==n-1 && pass!=9) {
                    b.pose.velocity={27,38,-19};
                    b.pose.spin={18,-27,51};
                }
                b.collision=0;
            } else if (pass<4) {
                int side=pass==1 ? 1-k : k-1;
                b.pose.origin.x=24.f*side;
                if (side==1 && (pass==2 || pass==3)) b.pose.origin.x+=pass==2 ? .001f : -.001f;
                b.pose.velocity.x=-600.f*side;
            } else if (pass==4) {
                const int dx[]={-1,0,1,0,0}, dy[]={0,0,0,-1,1};
                b.pose.origin={24.f*dx[k],24.f*dy[k],48};
                b.pose.velocity={-600.f*dx[k],-600.f*dy[k],0};
            } else if (k==1) {
                model=plank;
            } else {
                b.pose.origin.y=12.f*(k-1);
                if (pass==5) {
                    b.pose.origin.x=-24;
                    b.pose.velocity.x=600;
                } else {
                    b.pose.origin.z+=24;
                    b.pose.velocity.z=-600;
                }
            }
            checkResult(PADIVPAdd(s,k+1,model,&b));
        }
        if (pass==7 || pass==8) pin(s,1,pass==8,{0,0,1},{0,3,1},1);
        if (pass==9) pin(s,1,true,{0,1,0},{},1);
        if (pass==10) {
            pin(s,1,false,{},{0,1,2},1);
            pin(s,2,true,{0,0,1},{0,-1,2},1);
        }
        if (pass==11) pin(s,1,true,{1,2,-3},{0,4,-2},.65f);
        if (pass==13 || pass==14) pin(s,1,true,{0,0,1},{0,3,1},1,pass==13?.02f:1.5f);
        if (pass>=15) pin(s,1,true,{0,0,1},{0,3,1},1,0,pass);
        if (pass==12) {
            pin(s,3,false,{},{0,3,-1},.75f);
            checkResult(PADIVPAttachRope(s,2,3,{},{},24,24));
            pin(s,1,true,{1,0,0},{},1);
        }
        for (int tick=1;tick<=60;++tick) {
            PADIVPPose state[5]{};
            checkResult(PADIVPAdvance(s,state,n));
            int contacts=PADIVPContacts(s,nullptr,0);
            for (int k=0;k<n;++k) {
                const auto &x=state[k];
                auto p=x.origin,v=x.velocity,w=x.spin;
                auto q=x.rotation;
                std::printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d\n",
                    pass*10+k,tick,p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w,x.sleeping,contacts);
            }
        }
        PADIVPDestroy(s);
        PADIVPFreeSurface(shape);
        PADIVPFreeSurface(plank);
    }
}
